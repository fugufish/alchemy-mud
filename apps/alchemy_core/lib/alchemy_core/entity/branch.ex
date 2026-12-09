defmodule AlchemyCore.Entity.Branch do
  @moduledoc """
  The parent of one entity's subtree under `AlchemyCore.EntitySupervisor`.

  It traps exits and starts each subtree process itself, so every process is
  linked to it from the moment it is spawned. `start_link/1` keeps the
  `{entity_id, module, attach_data, opts}` tuple. `opts` carries `container`
  (default `false`), `parent_id` (default `nil`), and `strategy`
  (`:one_for_all` or `:rest_for_one`, default `:one_for_all`), plus
  `max_restarts` (default `3`) and `max_seconds` (default `5`). The Branch
  registers `{AlchemyCore.Entity.Branch, id}` with
  `%{parent: parent_id | nil, container: boolean}`.

  A Branch stops when the process that started it exits, even by `:kill`.
  That process is the root `DynamicSupervisor` or a container's `Contents`.
  `GenServer` handles the parent's `EXIT` itself, before `handle_info/2`, by
  running `terminate/2` and exiting with the same reason, which tears the
  subtree down. A killed Contents therefore leaves no orphaned child Branch
  (scenario S9).

  A non-container starts `child_specs/1` in order and then
  `AlchemyCore.Entity.Server`. A container starts those helpers, then a
  reserved `AlchemyCore.Entity.Contents` child (`shutdown: :infinity`), then
  the server. The Contents id is reserved only for containers; the server id
  is reserved for every entity. A helper that uses a reserved id is rejected
  on the existing invalid-spec path as `{:duplicate_id, id}`.

  The default `:one_for_all` strategy is used for non-container entities,
  including non-container roots. It treats any subtree exit, `:normal`
  included, as a failure of the whole subtree. Containers, including root
  containers such as the configured world, use `:rest_for_one`. The
  Branch ignores each child spec's `restart` field, emits
  `[:alchemy, :entity, :failed]`, tears the rest down in reverse start order
  honouring each `shutdown`, and starts a fresh subtree. For a durable entity,
  the Branch first reloads the current stored snapshot and updates
  `attach_data.components`; `child_specs/1` and the restarted Server's
  `init/1` receive that refreshed attach data. A transient entity uses the
  original `attach_data`.
  Only this strategy reruns `child_specs/1`.

  `:rest_for_one` restarts the failed child and the ones started after it,
  and keeps the earlier processes and their pids. A server exit restarts only
  the server; a Contents exit restarts Contents and the server; an earlier
  helper exit restarts that helper and everything after it. Every suffix
  restart, including a full suffix, reuses the specs stored from the first
  start. Each restarted suffix goes through the same readiness publication
  as a full restart, so the server's registry incarnation stays current.
  Each Branch keeps its own sliding failure window.

  Beyond `max_restarts` failures in `max_seconds` the Branch stops. A root
  Branch (`parent_id` nil) stops with `{:shutdown, :max_restarts}`. A
  parented Branch stops with `{:shutdown, {:max_restarts, final_reason}}`,
  where `final_reason` is the last failure cause. A parented Branch also
  emits `[:alchemy, :entity, :child, :restarted]` after a successful internal
  restart and `[:alchemy, :entity, :child, :gave_up]` once when it gives up.
  Both use measurements `%{count: 1}` and metadata
  `%{entity_id: id, container_id: parent_id, reason: final_reason}`. A failed
  restart start that itself consumes the budget emits no `:restarted`. Root
  Branches emit neither child event. Existing `:failed` metadata is unchanged.

  A nested supervisor handles its own internal restarts invisibly to core. If
  it gives up and exits, its exit fails this Branch and counts toward
  `max_restarts`.

  The `:failed` event fires for a subtree process failure, including a failed
  restart start or an unusable `child_specs/1` result on an `:one_for_all`
  restart, before teardown and the restart or give-up action. Its metadata
  is documented in `AlchemyCore.EventBus`. The first start never emits
  `:failed`; startup errors are returned to the caller. The first start runs
  in `init/1`, so it blocks that caller until startup completes.

  A branch crash is not handled by this failure path and emits no `:failed`
  event.
  """

  use GenServer, restart: :temporary, shutdown: :infinity

  alias AlchemyCore.Entity.{Contents, Server, Store}
  alias AlchemyCore.PluginRegistry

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
    container = Keyword.get(opts, :container, false) == true
    parent_id = Keyword.get(opts, :parent_id)
    strategy = Keyword.get(opts, :strategy, :one_for_all)

    case Registry.register(@registry, {__MODULE__, entity_id}, %{
           parent: parent_id,
           container: container
         }) do
      {:ok, _owner} ->
        start_first(entity_id, module, attach_data, opts, container, parent_id, strategy)

      {:error, {:already_registered, _pid}} ->
        {:stop, {:shutdown, {:already_attached, entity_id}}}
    end
  end

  defp start_first(entity_id, module, attach_data, opts, container, parent_id, strategy) do
    state = %{
      id: entity_id,
      module: module,
      attach_data: attach_data,
      opts: opts,
      specs: [],
      max_restarts: Keyword.get(opts, :max_restarts, 3),
      max_seconds: Keyword.get(opts, :max_seconds, 5),
      incarnation: 0,
      children: [],
      failures: [],
      restart_count: 0,
      container: container,
      parent_id: parent_id,
      strategy: strategy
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
        fail_exit(state, child_id, pid, reason)

      # Never the parent's EXIT: GenServer consumes that one before
      # handle_info/2 and stops this Branch (see the moduledoc).
      nil ->
        {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state), do: teardown(state.children)

  # Counts a failure of the current incarnation and reports it before any
  # teardown. `restart_from` is `:all` for `:one_for_all`, or the id where a
  # `:rest_for_one` suffix begins.
  defp fail_exit(state, child_id, failed_pid, reason) do
    state = account(state, child_id, reason)
    {keep, drop} = victims(state, failed_pid)
    teardown(drop)
    continue(%{state | children: keep}, reason, restart_from(state, child_id))
  end

  defp fail_start(state, child_id, reason, restart_from) do
    state = account(state, child_id, reason)
    continue(state, reason, restart_from)
  end

  defp continue(state, reason, restart_from) do
    if length(state.failures) > state.max_restarts do
      teardown(state.children)
      emit_gave_up(state, reason)
      {:stop, give_up_reason(state, reason), %{state | children: []}}
    else
      case restart(state, restart_from) do
        {:ok, state} ->
          emit_restarted(state, reason)
          {:noreply, state}

        {:error, {:invalid_child_specs, _reason} = error, state} ->
          fail_start(state, :child_specs, {:start_failed, error}, restart_from)

        {:error, child_id, next_reason, state} ->
          fail_start(state, child_id, next_reason, restart_from)
      end
    end
  end

  defp account(state, child_id, reason) do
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

    %{state | failures: failures, restart_count: restart_count}
  end

  defp restart(%{strategy: :rest_for_one} = state, from_id) do
    prefix = state.children
    specs = Enum.map(state.specs, &restart_server_spec/1)
    state = %{state | incarnation: state.incarnation + 1, specs: specs}

    case start_specs(%{state | children: []}, specs_from(state.specs, from_id)) do
      {:ok, started} ->
        {:ok, %{started | children: prefix ++ started.children}}

      {:error, child_id, reason, errored} ->
        {:error, child_id, reason, %{errored | children: prefix}}
    end
  end

  defp restart(state, :all), do: bring_up(state)

  defp restart_from(%{strategy: :rest_for_one}, child_id), do: child_id
  defp restart_from(_state, _child_id), do: :all

  # Earlier processes stay. The failed pid is already dead, so it is neither
  # kept nor stopped again. Everyone else is dropped for `:one_for_all`.
  defp victims(%{strategy: :rest_for_one, children: children}, failed_pid) do
    {prefix, [_failed | suffix]} =
      Enum.split_while(children, fn {_id, pid, _shutdown} -> pid != failed_pid end)

    {prefix, suffix}
  end

  defp victims(%{children: children}, failed_pid) do
    {[], Enum.reject(children, fn {_id, pid, _shutdown} -> pid == failed_pid end)}
  end

  defp give_up_reason(%{parent_id: nil}, _reason), do: {:shutdown, :max_restarts}
  defp give_up_reason(_state, reason), do: {:shutdown, {:max_restarts, reason}}

  defp emit_restarted(%{parent_id: nil}, _reason), do: :ok

  defp emit_restarted(state, reason) do
    :telemetry.execute(
      [:alchemy, :entity, :child, :restarted],
      %{count: 1},
      child_metadata(state, reason)
    )
  end

  defp emit_gave_up(%{parent_id: nil}, _reason), do: :ok

  defp emit_gave_up(state, reason) do
    :telemetry.execute(
      [:alchemy, :entity, :child, :gave_up],
      %{count: 1},
      child_metadata(state, reason)
    )
  end

  defp child_metadata(state, reason) do
    %{entity_id: state.id, container_id: state.parent_id, reason: reason}
  end

  defp specs_from(specs, from_id), do: Enum.drop_while(specs, &(&1.id != from_id))

  # Starts incarnation N + 1. `:one_for_all` calls `child_specs/1` again.
  # Invalid specs return `{:error, {:invalid_child_specs, reason}, state}`
  # before anything starts. On a later failure everything it started is torn
  # down and `{:error, child_id, reason, state}` is returned, where `reason`
  # is `{:start_failed, reason}` for a start function failure.
  defp bring_up(state) do
    case prepare_attach(state) do
      {:ok, state} ->
        state = %{state | incarnation: state.incarnation + 1, children: []}

        case build_specs(state) do
          {:ok, specs} ->
            start_specs(%{state | specs: specs})

          {:error, reason} ->
            {:error, {:invalid_child_specs, reason}, %{state | specs: [server_spec(state)]}}
        end

      {:error, reason} ->
        {:error, Server, {:start_failed, reason}, state}
    end
  end

  defp prepare_attach(%{incarnation: 0} = state), do: {:ok, state}

  defp prepare_attach(state) do
    if Keyword.get(state.opts, :durable, false) do
      repo = Keyword.get(state.opts, :repo, Alchemy.Repo)
      registry = Keyword.get(state.opts, :registry, PluginRegistry.table_name())
      modules = Enum.map(PluginRegistry.all(:components, registry), & &1.module)

      case Store.load(repo, state.id, modules) do
        {:ok, snapshot} ->
          {:ok,
           %{
             state
             | attach_data: %{state.attach_data | components: snapshot.components},
               opts: Keyword.merge(state.opts, origin: :stored, snapshot: snapshot)
           }}

        error ->
          error
      end
    else
      {:ok, state}
    end
  end

  defp start_specs(state), do: start_specs(state, state.specs)

  defp start_specs(state, specs) do
    with {:ok, children} <- start_children(specs, []),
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
  # throws or exits. Containers insert Contents between the helpers and the
  # server. `:rest_for_one` reuses the stored result and does not call this
  # again.
  defp build_specs(state) do
    extra =
      if function_exported?(state.module, :child_specs, 1),
        do: state.module.child_specs(state.attach_data),
        else: []

    if is_list(extra) do
      specs =
        Enum.map(extra, &Supervisor.child_spec(&1, [])) ++
          contents_specs(state) ++ [server_spec(state)]

      with :ok <- check_ids(specs), do: {:ok, specs}
    else
      {:error, {:bad_return, extra}}
    end
  catch
    kind, reason -> {:error, {kind, reason}}
  end

  defp contents_specs(%{container: true} = state), do: [contents_spec(state)]
  defp contents_specs(_state), do: []

  defp contents_spec(state) do
    %{
      id: Contents,
      start: {Contents, :start_link, [state.id]},
      shutdown: :infinity
    }
  end

  defp server_spec(state) do
    %{
      id: Server,
      start: {Server, :start_link, [{state.id, state.module, state.attach_data, state.opts}]},
      shutdown: 5_000
    }
  end

  defp restart_server_spec(
         %{id: Server, start: {Server, :start_link, [{id, module, data, opts}]}} = spec
       ) do
    if Keyword.get(opts, :durable, false) do
      %{
        spec
        | start: {Server, :start_link, [{id, module, data, Keyword.put(opts, :origin, :restart)}]}
      }
    else
      spec
    end
  end

  defp restart_server_spec(spec), do: spec

  # The server spec is last, so an extra child using its id, or the reserved
  # Contents id, is a duplicate.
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
