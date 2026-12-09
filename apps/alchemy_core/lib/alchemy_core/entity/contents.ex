defmodule AlchemyCore.Entity.Contents do
  @moduledoc """
  The child list of one container, started by `AlchemyCore.Entity.Branch`
  between the container's helpers and its server.

  Contents is a linked, exit-trapping process. It starts each child Branch
  with `AlchemyCore.Entity.Branch.start_link/1` from this process and tracks
  it as a temporary, one-for-one child. It does not replace a Branch that
  stops. A child's internal server restart stays inside that Branch, so
  Contents and its siblings keep their pids.

  `start_child/2` is a `GenServer.call/3` with timeout `:infinity`: a slow
  first start blocks only this container's Contents. While this process is
  alive it registers `{AlchemyCore.Entity.Contents, container_id}`.
  `children/1` uses the default call timeout. Because a slow child start
  blocks its Contents, attaching or detaching under the same container from
  a child's `init/1` or `child_specs/1` deadlocks.

  On a child exit, Contents removes that child. A give-up exit of
  `{:shutdown, {:max_restarts, final_reason}}` emits `:child_failed` with
  `final_reason`; any other unexpected exit emits the actual reason.

  A durable child (`durable: true` in its start opts) that gives up this way
  is first quarantined by a linked `AlchemyCore.Entity.Quarantine` worker,
  which emits `:child_failed` after its first write attempt; Contents never
  waits on that write. A give-up caused by a Store load failure is not
  quarantined. One caused by a DB error schedules a bounded automatic load
  pass for this container. The
  event uses `type: :child_failed`, `schema_version: 1`,
  `source: {:system, :entity_supervision}`, `target: {:entity, container_id}`,
  and `payload: %{child_id: child_id, reason: reason}`. `terminate_child/2`
  and Contents' own shutdown emit nothing. Shutdown stops the child Branches
  synchronously in reverse attach order and clears the registration. Starting
  Contents does not rehydrate children. Durable children are loaded
  by `AlchemyCore.Entity.Loader` passes, triggered after the container server
  becomes ready or explicitly with `Loader.trigger/2`.
  """

  use GenServer

  alias AlchemyCore.Entity.{Branch, Loader, Quarantine}
  alias AlchemyCore.EventBus

  @registry AlchemyCore.Registry
  @max_db_retries 5
  @db_retry_base_ms 200

  @doc false
  def start_link(container_id) do
    GenServer.start_link(__MODULE__, container_id)
  end

  @doc """
  Starts a child Branch from this process and returns its pid.

  `args` is the `{entity_id, module, attach_data, opts}` tuple accepted by
  `Branch.start_link/1`. The call waits until that start finishes.
  """
  @spec start_child(pid(), {term(), module(), term(), keyword()}) ::
          {:ok, pid()} | {:error, term()}
  def start_child(contents, args) do
    GenServer.call(contents, {:start_child, args}, :infinity)
  end

  @doc "Stops the child Branch `entity_id`. Emits no failure event."
  @spec terminate_child(pid(), term()) :: :ok | {:error, :not_found}
  def terminate_child(contents, entity_id) do
    GenServer.call(contents, {:terminate_child, entity_id}, :infinity)
  end

  @doc "Live child Branches as `[{entity_id, branch_pid}]` in attach order."
  @spec children(pid()) :: [{term(), pid()}]
  def children(contents), do: GenServer.call(contents, :children)

  @impl true
  def init(container_id) do
    Process.flag(:trap_exit, true)

    case Registry.register(@registry, {__MODULE__, container_id}, nil) do
      {:ok, _owner} ->
        {:ok,
         %{
           container_id: container_id,
           children: [],
           meta: %{},
           loader: nil,
           db_retries: 0,
           retry_pending: nil
         }}

      {:error, {:already_registered, _pid}} ->
        {:stop, {:already_started, container_id}}
    end
  end

  @impl true
  def handle_call({:start_child, {entity_id, _module, _data, opts} = args}, _from, state) do
    case Branch.start_link(args) do
      {:ok, pid} ->
        child = {entity_id, pid, branch_shutdown()}
        meta = Map.put(state.meta, pid, child_meta(opts))
        {:reply, {:ok, pid}, %{state | children: state.children ++ [child], meta: meta}}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:terminate_child, entity_id}, _from, state) do
    case List.keytake(state.children, entity_id, 0) do
      {{^entity_id, pid, shutdown}, children} ->
        stop(pid, shutdown)
        {:reply, :ok, %{state | children: children, meta: Map.delete(state.meta, pid)}}

      nil ->
        {:reply, {:error, :not_found}, state}
    end
  end

  def handle_call(:children, _from, state) do
    live =
      for {id, pid, _shutdown} <- state.children, Process.alive?(pid), do: {id, pid}

    {:reply, live, state}
  end

  @impl true
  def handle_info({:start_loader, caller, ref, opts}, state) do
    if loader_running?(state) do
      send(caller, {:loader_started, ref, state.loader})
      {:noreply, state}
    else
      state = launch_loader(state, opts)
      send(caller, {:loader_started, ref, state.loader})
      {:noreply, state}
    end
  end

  # A pass already running may have scanned before the failed Branch went
  # away, so one more pass is queued for its exit rather than dropped.
  def handle_info({:retry_load, opts}, state) do
    if loader_running?(state) do
      {:noreply, %{state | retry_pending: opts}}
    else
      {:noreply, start_retry_pass(state, opts)}
    end
  end

  def handle_info({:EXIT, pid, reason}, state) do
    cond do
      pid == state.loader ->
        state = %{state | loader: nil}

        case state.retry_pending do
          nil -> {:noreply, state}
          opts -> {:noreply, start_retry_pass(%{state | retry_pending: nil}, opts)}
        end

      true ->
        case List.keyfind(state.children, pid, 1) do
          {child_id, ^pid, _shutdown} ->
            {meta, metas} = Map.pop(state.meta, pid, %{durable: false})
            state = %{state | children: List.keydelete(state.children, pid, 1), meta: metas}
            {:noreply, child_exited(state, child_id, meta, reason)}

          nil ->
            {:noreply, state}
        end
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    Registry.unregister(@registry, {__MODULE__, state.container_id})
    if state.loader, do: Process.exit(state.loader, :shutdown)
    teardown(state.children)
  end

  defp child_exited(state, child_id, %{durable: true} = meta, {:shutdown, {:max_restarts, final}}) do
    container_id = state.container_id

    cond do
      Quarantine.db_failure?(final) ->
        emit_child_failed(container_id, child_id, final)
        schedule_db_retry(state, meta)

      Quarantine.store_failure?(final) ->
        emit_child_failed(container_id, child_id, final)
        state

      true ->
        {:ok, _worker} =
          Quarantine.start_link(meta.repo, child_id, container_id, final, fn ->
            emit_child_failed(container_id, child_id, final)
          end)

        state
    end
  end

  defp child_exited(state, child_id, _meta, reason) do
    emit_child_failed(state.container_id, child_id, failure_reason(reason))
    state
  end

  # The loader waits for the dead Branch's registration to clear before it
  # reloads, so the retry pass sees a fresh row. `db_retries` counts passes
  # actually started, so a merged or queued retry does not spend the budget.
  defp schedule_db_retry(%{db_retries: retries} = state, _meta) when retries >= @max_db_retries,
    do: state

  defp schedule_db_retry(state, meta) do
    delay = @db_retry_base_ms * Integer.pow(2, state.db_retries)
    Process.send_after(self(), {:retry_load, [repo: meta.repo, registry: meta.registry]}, delay)
    state
  end

  defp start_retry_pass(%{db_retries: retries} = state, _opts) when retries >= @max_db_retries,
    do: state

  defp start_retry_pass(state, opts) do
    state = launch_loader(state, opts)
    %{state | db_retries: state.db_retries + 1}
  end

  defp loader_running?(state), do: is_pid(state.loader) and Process.alive?(state.loader)

  defp launch_loader(state, opts) do
    {:ok, pid} = Loader.start_link(self(), state.container_id, opts)
    %{state | loader: pid}
  end

  defp child_meta(opts) do
    %{
      durable: Keyword.get(opts, :durable, false),
      repo: Keyword.get(opts, :repo, Alchemy.Repo),
      registry: Keyword.get(opts, :registry, AlchemyCore.PluginRegistry.table_name())
    }
  end

  defp emit_child_failed(container_id, child_id, reason) do
    EventBus.emit(%{
      type: :child_failed,
      schema_version: 1,
      source: {:system, :entity_supervision},
      target: {:entity, container_id},
      payload: %{child_id: child_id, reason: reason}
    })
  end

  defp failure_reason({:shutdown, {:max_restarts, final_reason}}), do: final_reason
  defp failure_reason(reason), do: reason

  defp branch_shutdown do
    %{shutdown: shutdown} = Supervisor.child_spec(Branch, [])
    shutdown
  end

  defp teardown(children) do
    children |> Enum.reverse() |> Enum.each(fn {_id, pid, shutdown} -> stop(pid, shutdown) end)
  end

  defp stop(pid, :brutal_kill) do
    Process.exit(pid, :kill)
    await_exit(pid)
  end

  defp stop(pid, timeout) do
    Process.exit(pid, :shutdown)

    receive do
      {:EXIT, ^pid, reason} -> reason
    after
      timeout ->
        Process.exit(pid, :kill)
        await_exit(pid)
    end
  end

  defp await_exit(pid) do
    receive do
      {:EXIT, ^pid, reason} -> reason
    end
  end
end
