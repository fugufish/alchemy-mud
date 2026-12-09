defmodule AlchemyCore.Entity.Server do
  @moduledoc """
  The process that runs an entity's `Alchemy.Entity` callbacks. Started last
  in the entity subtree by `AlchemyCore.Entity.Branch`, it registers the
  entity's address `{AlchemyCore.Entity, id}` only when the Branch publishes
  it as ready.

  In a container, a server exit restarts only the server, from the spec
  stored at the first start. A durable server reloads its latest Store snapshot
  before calling `init/1`; a transient server receives its original
  `attach_data`. The new server is published as ready the same way. The
  container's helpers, Contents and children keep their pids.

  Durable servers save dirty components every `flush_interval_ms` (5,000 ms by
  default, configured under `AlchemyCore.Entity.Server`). `flush/1` saves
  synchronously, `dispatch_and_save/2` handles an event and saves before
  replying, and `pause_flush/1` cancels future timer ticks for this incarnation.
  Changes since the last successful flush can be lost on a hard crash. Only
  `:normal`, `:shutdown`, and `{:shutdown, _}` termination reasons attempt a
  final best-effort flush; callback failures and `:kill` do not save
  post-flush changes.

  `children/1` takes a container's ready server pid and returns
  `AlchemyCore.EntitySupervisor.children/1` for that container. It does not
  call the server, so an entity may call it on `self()` from its callbacks.

  The server keeps the entity's `AlchemyCore.Entity.Index` membership. It
  opens a pending index context before `init/1`, seeded with the keys of a
  `%Alchemy.Entity.Components{}` passed as `attach_data.components`, so
  spawned entities are indexed without plugin code. Component writes made
  through `Alchemy.Entity.Components` in this process update that context.
  When the Branch publishes it as ready, the server registers its keys and
  its Branch parent with the index. `terminate/2` removes its rows before
  calling the entity's `terminate/2`; a killed server is cleaned up by the
  index's monitor.
  """

  use GenServer

  alias Alchemy.Entity.Components
  alias AlchemyCore.Entity.Index
  alias AlchemyCore.Entity.Store
  alias AlchemyCore.Entity.Loader
  alias AlchemyCore.EventBus.{Route, Subscription}
  alias AlchemyCore.PluginRegistry

  @registry AlchemyCore.Registry

  @doc false
  def start_link({entity_id, module, attach_data}) do
    start_link({entity_id, module, attach_data, []})
  end

  def start_link({entity_id, module, attach_data, opts}) do
    GenServer.start_link(__MODULE__, {entity_id, module, attach_data, opts})
  end

  def flush(server), do: GenServer.call(server, :flush)
  def dirty(server), do: GenServer.call(server, :dirty)
  def pause_flush(server), do: GenServer.call(server, :pause_flush)
  def dispatch_and_save(server, event), do: GenServer.call(server, {:dispatch_and_save, event})

  @doc """
  The live child IDs of the container whose ready server is `server`. Same
  result as `AlchemyCore.EntitySupervisor.children/1`; `{:error, :not_found}`
  when `server` is not a ready entity server.
  """
  @spec children(pid()) ::
          {:ok, [term()]} | {:error, :not_found | :not_container | :unavailable}
  def children(server) do
    case for({AlchemyCore.Entity, id} <- Registry.keys(@registry, server), do: id) do
      [id | _] -> AlchemyCore.EntitySupervisor.children(id)
      [] -> {:error, :not_found}
    end
  end

  @impl true
  def init({entity_id, module, attach_data, opts}) do
    Process.flag(:trap_exit, true)
    durable = Keyword.get(opts, :durable, false)

    interval =
      :alchemy_core
      |> Application.get_env(__MODULE__, [])
      |> Keyword.get(:flush_interval_ms, 5_000)

    with :ok <- validate_interval(durable, interval),
         {:ok, snapshot, attach_data} <- resolve_attach(entity_id, attach_data, opts),
         :ok <- Index.enter(entity_id) do
      seed_spawned_keys(attach_data)
      init_entity(entity_id, module, attach_data, durable, snapshot, opts, interval)
    else
      {:error, reason} -> {:stop, reason}
    end
  end

  defp init_entity(entity_id, module, attach_data, durable, snapshot, opts, interval) do
    case module.init(attach_data) do
      {:ok, entity_state} ->
        timer = if durable, do: Process.send_after(self(), :flush_tick, interval), else: nil

        state = %{
          id: entity_id,
          module: module,
          entity_state: entity_state,
          seq: 0,
          phase: :pending,
          durable: durable,
          snapshot: snapshot,
          repo: Keyword.get(opts, :repo, Alchemy.Repo),
          registry: Keyword.get(opts, :registry, PluginRegistry.table_name()),
          launch_loader:
            durable and Keyword.get(opts, :container, false) and
              Keyword.get(opts, :origin) != :spawn_first,
          timer: timer,
          flush_interval: interval,
          flush_paused: false
        }

        {:ok, sync_components(state)}

      {:stop, reason} ->
        {:stop, reason}

      other ->
        {:stop, {:bad_return, other}}
    end
  end

  @impl true
  def handle_call({:publish_ready, incarnation}, _from, state) do
    {:ok, _owner} = Registry.register(@registry, {AlchemyCore.Entity, state.id}, incarnation)
    :ok = Index.track_parent(branch_parent(state.id))
    :ok = register_index(state.id)
    :ok = Index.mark_live()
    if state.launch_loader, do: send(self(), :launch_loader)
    {:reply, :ok, %{state | phase: :live}}
  end

  def handle_call({:dispatch, event}, _from, state) do
    {reply, state} = handle_event(event, state)
    {:reply, reply, state}
  end

  def handle_call({:dispatch_and_save, event}, _from, state) do
    {reply, state} = handle_event(event, state)

    case save(state) do
      {{:ok, _snapshot}, state} -> {:reply, {:ok, reply}, state}
      {{:error, reason}, state} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call(:flush, _from, state) do
    {reply, state} = save(state)
    {:reply, reply, state}
  end

  def handle_call(:dirty, _from, state) do
    dirty = if state.durable, do: Components.dirty(state.snapshot.components), else: MapSet.new()
    {:reply, dirty, state}
  end

  def handle_call(:pause_flush, _from, state) do
    if state.timer, do: Process.cancel_timer(state.timer)
    {:reply, :ok, %{state | timer: nil, flush_paused: true}}
  end

  @impl true
  def handle_cast({:emit, event}, state) do
    {_reply, state} = handle_event(event, state)
    {:noreply, state}
  end

  @impl true
  def handle_info({:alchemy_entity_index, :reregister}, state) do
    if state.phase == :live, do: :ok = register_index(state.id)
    {:noreply, state}
  end

  def handle_info(:launch_loader, state) do
    _ = Loader.trigger(state.id, repo: state.repo, registry: state.registry)
    {:noreply, state}
  end

  def handle_info({:loader_started, _ref, _pid}, state), do: {:noreply, state}

  def handle_info({:loader_error, _ref, reason}, state) do
    :logger.error("entity child loader failed to start: #{inspect(reason)}")
    {:noreply, state}
  end

  def handle_info(:flush_tick, state) do
    state =
      if state.flush_paused do
        state
      else
        {_result, state} = save(state)
        state
      end

    timer =
      if state.durable and not state.flush_paused,
        do: Process.send_after(self(), :flush_tick, state.flush_interval),
        else: nil

    {:noreply, %{state | timer: timer}}
  end

  # Mirrors the default `use GenServer` handle_info/2 (calling `super` here is
  # deprecated), so trapped EXITs and stray messages are logged and ignored.
  def handle_info(msg, state) do
    :logger.error(
      %{
        label: {GenServer, :no_handle_info},
        report: %{module: __MODULE__, message: msg, name: self()}
      },
      %{
        domain: [:otp, :elixir],
        error_logger: %{tag: :error_msg},
        report_cb: &GenServer.format_report/1
      }
    )

    {:noreply, state}
  end

  @impl true
  def terminate(reason, state) do
    if state.durable and
         (reason == :normal or reason == :shutdown or
            match?({:shutdown, _}, reason)) do
      _ = save(state)
    end

    Index.unregister_self()
    state.module.terminate(reason, state.entity_state)
  end

  defp seed_spawned_keys(%{components: %Components{data: data}}),
    do: Index.track_all(Map.keys(data))

  defp seed_spawned_keys(_attach_data), do: :ok

  defp branch_parent(id) do
    case Registry.lookup(@registry, {AlchemyCore.Entity.Branch, id}) do
      [{_branch, %{parent: parent}} | _] -> parent
      [] -> nil
    end
  end

  defp register_index(id) do
    {keys, parent} = Index.tracked()
    Index.register(id, parent, keys)
  end

  defp handle_event(event, state) do
    seq = state.seq + 1
    event = %{event | seq: seq}

    Process.put(Subscription.context_key(), event)

    {:ok, reply, entity_state} =
      try do
        state.module.handle_event(event, state.entity_state)
      after
        Process.delete(Subscription.context_key())
      end

    result = Route.run_chain(event, [{{:entity, state.id}, reply}])
    state = %{state | seq: seq, entity_state: entity_state}
    {result, sync_components(state)}
  end

  defp sync_components(
         %{durable: true, entity_state: %{components: %Components{} = components}} = state
       ) do
    %{state | snapshot: %{state.snapshot | components: components}}
  end

  defp sync_components(state), do: state

  defp save(%{durable: false} = state), do: {{:error, :not_durable}, state}

  defp save(state) do
    case Store.save(state.repo, state.snapshot) do
      {:ok, snapshot} ->
        entity_state =
          case state.entity_state do
            %{components: %Components{}} = entity_state ->
              %{entity_state | components: snapshot.components}

            entity_state ->
              entity_state
          end

        {{:ok, snapshot}, %{state | snapshot: snapshot, entity_state: entity_state}}

      {:error, reason} ->
        {{:error, reason}, state}
    end
  end

  defp validate_interval(false, _interval), do: :ok
  defp validate_interval(true, interval) when is_integer(interval) and interval > 0, do: :ok
  defp validate_interval(true, interval), do: {:error, {:invalid_flush_interval, interval}}

  defp resolve_attach(_id, attach_data, opts) do
    case {Keyword.get(opts, :durable, false), Keyword.get(opts, :origin)} do
      {true, :restart} ->
        repo = Keyword.get(opts, :repo, Alchemy.Repo)
        registry = Keyword.get(opts, :registry, PluginRegistry.table_name())
        modules = Enum.map(PluginRegistry.all(:components, registry), & &1.module)

        case Store.load(repo, attach_data.id, modules) do
          {:ok, snapshot} -> {:ok, snapshot, %{attach_data | components: snapshot.components}}
          error -> error
        end

      {true, _origin} ->
        {:ok, Keyword.fetch!(opts, :snapshot), attach_data}

      {false, _origin} ->
        {:ok, nil, attach_data}
    end
  end
end
