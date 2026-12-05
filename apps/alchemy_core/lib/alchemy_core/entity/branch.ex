defmodule AlchemyCore.Entity.Branch do
  @moduledoc """
  The parent of one entity's subtree under `AlchemyCore.EntitySupervisor`.

  It traps exits and starts each subtree process itself, the entity's
  `child_specs/1` in order and then `AlchemyCore.Entity.Server`, so every
  process is linked to it from the moment it is spawned. Any exit of a
  subtree process, `:normal` included, fails the whole subtree: the Branch
  ignores each child spec's `restart` field, emits
  `[:alchemy, :entity, :failed]`, tears the rest down in reverse start
  order honouring each `shutdown`, and starts a fresh subtree, calling
  `child_specs/1` again with the original `attach_data`, up to
  `max_restarts` failures in `max_seconds`. Beyond that it stops with
  `{:shutdown, :max_restarts}`.

  A nested supervisor handles its own internal restarts invisibly to core. If
  it gives up and exits, its exit fails the whole entity and counts toward
  `max_restarts`.

  The `:failed` event fires for a subtree process failure, including a failed
  restart start or an unusable `child_specs/1` result on restart, before
  teardown and the restart/give-up action. Its metadata
  is documented in `AlchemyCore.EventBus`.
  The first start never emits `:failed`; startup errors are returned by
  `attach/4`. The first start runs in `init/1`, so it blocks the shared root
  and `attach/4` receives its result only after startup completes.

  A branch crash is not handled by this failure path and emits no `:failed`
  event.
  """

  use GenServer, restart: :temporary, shutdown: :infinity

  alias AlchemyCore.Entity.Server

  @registry AlchemyCore.Registry
  @publish_timeout 5_000

  @doc false
  def start_link({_entity_id, _module, _attach_data, _opts} = args) do
    GenServer.start_link(__MODULE__, args)
  end

  @doc "The current subtree as `[{child_id, pid}]` in start order."
  @spec children(pid()) :: [{term(), pid()}]
  def children(branch), do: GenServer.call(branch, :children)

  @impl true
  def init({entity_id, module, attach_data, opts}) do
    Process.flag(:trap_exit, true)

    case Registry.register(@registry, {__MODULE__, entity_id}, nil) do
      {:ok, _owner} ->
        start_first(entity_id, module, attach_data, opts)

      {:error, {:already_registered, _pid}} ->
        {:stop, {:shutdown, {:already_attached, entity_id}}}
    end
  end

  defp start_first(entity_id, module, attach_data, opts) do
    state = %{
      id: entity_id,
      module: module,
      attach_data: attach_data,
      specs: [],
      max_restarts: Keyword.get(opts, :max_restarts, 3),
      max_seconds: Keyword.get(opts, :max_seconds, 5),
      incarnation: 0,
      children: [],
      failures: [],
      restart_count: 0
    }

    case bring_up(state) do
      {:ok, state} ->
        {:ok, state}

      {:error, {:invalid_child_specs, _reason} = error, _state} ->
        Registry.unregister(@registry, {__MODULE__, entity_id})
        {:stop, {:shutdown, error}}

      {:error, child_id, reason, _state} ->
        Registry.unregister(@registry, {__MODULE__, entity_id})
        {:stop, {:shutdown, {:init_failed, {child_id, unwrap_start(reason)}}}}
    end
  end

  @impl true
  def handle_call(:children, _from, state) do
    {:reply, Enum.map(state.children, fn {id, pid, _shutdown} -> {id, pid} end), state}
  end

  @impl true
  def handle_info({:EXIT, pid, reason}, state) do
    case List.keyfind(state.children, pid, 1) do
      {child_id, ^pid, _shutdown} ->
        children = List.keydelete(state.children, pid, 1)
        fail(%{state | children: children}, child_id, reason)

      nil ->
        {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state), do: teardown(state.children)

  # Counts a failure of the current incarnation, reports it, tears the rest
  # of the incarnation down and restarts or gives up.
  defp fail(state, child_id, reason) do
    now = System.monotonic_time(:millisecond)
    failures = [now | Enum.filter(state.failures, &(now - &1 < state.max_seconds * 1_000))]
    restart_count = state.restart_count + 1
    action = if length(failures) > state.max_restarts, do: :give_up, else: :restart

    :telemetry.execute([:alchemy, :entity, :failed], %{count: 1}, %{
      entity_id: state.id,
      module: state.module,
      incarnation: state.incarnation,
      subtree: Enum.map(state.specs, & &1.id),
      failed_child: child_id,
      reason: reason,
      restart_count: restart_count,
      max_restarts: state.max_restarts,
      action: action
    })

    teardown(state.children)
    state = %{state | children: [], failures: failures, restart_count: restart_count}

    case action do
      :give_up ->
        {:stop, {:shutdown, :max_restarts}, state}

      :restart ->
        case bring_up(state) do
          {:ok, state} ->
            {:noreply, state}

          {:error, {:invalid_child_specs, _reason} = error, state} ->
            fail(state, :child_specs, {:start_failed, error})

          {:error, child_id, reason, state} ->
            fail(state, child_id, reason)
        end
    end
  end

  # Starts incarnation N + 1, calling `child_specs/1` again. Invalid specs
  # return `{:error, {:invalid_child_specs, reason}, state}` before anything
  # starts. On a later failure everything it started is torn down and
  # `{:error, child_id, reason, state}` is returned, where `reason` is
  # `{:start_failed, reason}` for a start function failure.
  defp bring_up(state) do
    state = %{state | incarnation: state.incarnation + 1, children: []}

    case build_specs(state) do
      {:ok, specs} ->
        start_specs(%{state | specs: specs})

      {:error, reason} ->
        {:error, {:invalid_child_specs, reason}, %{state | specs: [server_spec(state)]}}
    end
  end

  defp start_specs(state) do
    with {:ok, children} <- start_children(state.specs, []),
         :ok <- check_exits(children),
         :ok <- publish(children, state.incarnation) do
      {:ok, %{state | children: children}}
    else
      {:error, child_id, reason, live} ->
        teardown(live)
        {:error, child_id, reason, state}
    end
  end

  defp start_children([], started), do: {:ok, Enum.reverse(started)}

  defp start_children([spec | rest], started) do
    case start_child(spec) do
      {:ok, pid} ->
        start_children(rest, [{spec.id, pid, shutdown(spec)} | started])

      {:error, reason} ->
        {:error, spec.id, {:start_failed, reason}, Enum.reverse(started)}
    end
  end

  defp start_child(%{start: {m, f, a}}) do
    case apply(m, f, a) do
      {:ok, pid} when is_pid(pid) -> {:ok, pid}
      {:ok, pid, _info} when is_pid(pid) -> {:ok, pid}
      :ignore -> {:error, :ignore}
      {:error, reason} -> {:error, reason}
      other -> {:error, {:bad_return, other}}
    end
  catch
    kind, reason -> {:error, {kind, reason}}
  end

  # A child that exited after its start returned has its EXIT queued already.
  defp check_exits(children) do
    Enum.reduce_while(children, :ok, fn {child_id, pid, _shutdown}, :ok ->
      receive do
        {:EXIT, ^pid, reason} ->
          {:halt, {:error, child_id, reason, List.keydelete(children, pid, 1)}}
      after
        0 -> {:cont, :ok}
      end
    end)
  end

  defp publish(children, incarnation) do
    {Server, server, _shutdown} = List.keyfind(children, Server, 0)
    others = List.keydelete(children, Server, 0)

    try do
      :ok = GenServer.call(server, {:publish_ready, incarnation}, @publish_timeout)
    catch
      :exit, {:timeout, _call} ->
        Process.exit(server, :kill)
        await_exit(server)
        {:error, Server, :publish_timeout, others}

      :exit, _call_reason ->
        {:error, Server, await_exit(server), others}
    end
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

  # Returns `{:ok, specs}` or `{:error, reason}`, where `reason` is
  # `{:duplicate_id, id}`, `{:bad_return, value}` for a non-list, or
  # `{kind, reason}` when `child_specs/1` or spec normalization raises,
  # throws or exits.
  defp build_specs(state) do
    extra =
      if function_exported?(state.module, :child_specs, 1),
        do: state.module.child_specs(state.attach_data),
        else: []

    if is_list(extra) do
      specs = Enum.map(extra, &Supervisor.child_spec(&1, [])) ++ [server_spec(state)]

      with :ok <- check_ids(specs), do: {:ok, specs}
    else
      {:error, {:bad_return, extra}}
    end
  catch
    kind, reason -> {:error, {kind, reason}}
  end

  defp server_spec(state) do
    %{
      id: Server,
      start: {Server, :start_link, [{state.id, state.module, state.attach_data}]},
      shutdown: 5_000
    }
  end

  # The server spec is last, so an extra child using its id is a duplicate.
  defp check_ids(specs) do
    specs
    |> Enum.map(& &1.id)
    |> Enum.reduce_while(MapSet.new(), fn id, seen ->
      if MapSet.member?(seen, id),
        do: {:halt, {:error, {:duplicate_id, id}}},
        else: {:cont, MapSet.put(seen, id)}
    end)
    |> case do
      {:error, _reason} = error -> error
      _seen -> :ok
    end
  end

  defp shutdown(%{shutdown: shutdown}), do: shutdown
  defp shutdown(%{type: :supervisor}), do: :infinity
  defp shutdown(_spec), do: 5_000

  defp unwrap_start({:start_failed, reason}), do: reason
  defp unwrap_start(reason), do: reason
end
