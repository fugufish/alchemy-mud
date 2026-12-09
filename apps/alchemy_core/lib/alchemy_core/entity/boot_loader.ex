defmodule AlchemyCore.Entity.BootLoader do
  @moduledoc """
  Attaches the configured saved world after plugin registrations are installed.

  It monitors every world it loads and emits one
  `[:alchemy, :entity, :world, :offline]` event, with severity `:critical`,
  when the world Branch gives up, when a first attach fails, or when
  EntitySupervisor goes down with the world. An intentional detach emits
  nothing. A lost world is not reattached automatically.
  """

  use GenServer

  require Logger

  alias AlchemyCore.Entity.Store
  alias AlchemyCore.EntitySupervisor
  alias AlchemyCore.PluginRegistry

  @registry AlchemyCore.Registry

  def start_link(opts) do
    opts = Keyword.merge(Application.get_env(:alchemy_core, __MODULE__, []), opts)
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  def load(world_id, opts \\ []),
    do: GenServer.call(__MODULE__, {:load, world_id, opts}, :infinity)

  @doc false
  # Called by `EntitySupervisor.detach/1` before it stops a root Branch, so
  # each BootLoader monitoring that world treats the coming `:shutdown` as
  # intentional. A send per watcher; a no-op when none is running.
  @spec notify_detached(term()) :: :ok
  def notify_detached(entity_id) do
    spec = [{{{__MODULE__, :_}, :"$1", :"$2"}, [{:==, :"$2", {:const, entity_id}}], [:"$1"]}]

    for pid <- Registry.select(@registry, spec), do: send(pid, {:detached, entity_id})
    :ok
  end

  @impl true
  def init(opts) do
    {:ok, _owner} = Registry.register(@registry, {__MODULE__, self()}, nil)

    state = %{
      world_id: Keyword.get(opts, :world_id),
      repo: Keyword.get(opts, :repo, Alchemy.Repo),
      registry: Keyword.get(opts, :registry, PluginRegistry.table_name()),
      monitored: nil
    }

    {:ok, state, {:continue, :boot}}
  end

  @impl true
  def handle_continue(:boot, %{world_id: nil} = state), do: {:noreply, state}

  def handle_continue(:boot, state) do
    {_result, state} = load_world(state.world_id, state.repo, state.registry, state)
    {:noreply, state}
  end

  @impl true
  def handle_call({:load, id, opts}, _from, state) do
    case state.monitored do
      %{id: other} when other != id ->
        {:reply, {:error, {:already_monitoring, other}}, state}

      _ ->
        repo = Keyword.get(opts, :repo, state.repo)
        registry = Keyword.get(opts, :registry, state.registry)
        {result, state} = load_world(id, repo, registry, state)
        {:reply, result, state}
    end
  end

  @impl true
  def handle_info({:detached, id}, %{monitored: %{id: id} = monitored} = state) do
    {:noreply, %{state | monitored: %{monitored | detaching: true}}}
  end

  def handle_info(
        {:DOWN, ref, :process, pid, reason},
        %{monitored: %{branch: pid, ref: ref}} = state
      ) do
    case {reason, state.monitored.detaching} do
      {:shutdown, true} ->
        {:noreply, unmonitor(state)}

      {{:shutdown, :max_restarts}, _detaching} ->
        offline(state, :max_restarts)

      _other ->
        offline(state, reason)
    end
  end

  def handle_info(
        {:DOWN, ref, :process, pid, reason},
        %{monitored: %{supervisor: pid, supervisor_ref: ref}} = state
      ) do
    offline(state, {:entity_supervisor_down, reason})
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp offline(%{monitored: monitored} = state, reason) do
    Logger.critical("world #{monitored.id} is offline: #{inspect(reason)}")
    emit_offline(monitored.id, reason)
    {:noreply, unmonitor(state)}
  end

  defp unmonitor(%{monitored: nil} = state), do: state

  defp unmonitor(%{monitored: monitored} = state) do
    Process.demonitor(monitored.ref, [:flush])
    Process.demonitor(monitored.supervisor_ref, [:flush])
    Registry.update_value(@registry, {__MODULE__, self()}, fn _ -> nil end)
    %{state | monitored: nil}
  end

  defp emit_offline(id, reason) do
    :telemetry.execute([:alchemy, :entity, :world, :offline], %{count: 1}, %{
      entity_id: id,
      severity: :critical,
      reason: reason
    })
  end

  # A world already attached at the root is returned before any DB read, so a
  # redundant load cannot report a live world offline.
  defp load_world(id, repo, registry, state) do
    result =
      case live_root(id) do
        nil -> do_load_world(id, repo, registry)
        branch -> {:ok, branch}
      end

    case result do
      {:ok, branch} ->
        {{:ok, branch}, monitor_world(state, id, branch)}

      {:error, reason} ->
        if live_root(id) == nil do
          Logger.critical("world #{id} failed to attach: #{inspect(reason)}")
          emit_offline(id, reason)
        end

        {{:error, reason}, state}
    end
  end

  defp live_root(id) do
    case Registry.lookup(@registry, {AlchemyCore.Entity.Branch, id}) do
      [{pid, %{parent: nil}}] -> pid
      _ -> nil
    end
  end

  defp monitor_world(%{monitored: %{id: id, branch: branch}} = state, id, branch), do: state

  defp monitor_world(state, id, branch) do
    state = unmonitor(state)
    supervisor = Process.whereis(EntitySupervisor)
    Registry.update_value(@registry, {__MODULE__, self()}, fn _ -> id end)

    monitored = %{
      id: id,
      branch: branch,
      ref: Process.monitor(branch),
      supervisor: supervisor,
      supervisor_ref: Process.monitor(supervisor),
      detaching: false
    }

    %{state | monitored: monitored}
  end

  defp do_load_world(id, repo, registry) do
    with {:ok, row} <- preflight(repo, id),
         true <- row.quarantined_at == nil,
         {:ok, registration} <- resolve_type(registry, row),
         {:ok, snapshot} <- load_snapshot(repo, registry, id) do
      attach(id, registration, snapshot, repo, registry)
    else
      false ->
        {:error, :quarantined}

      {:unknown_type, row} ->
        :telemetry.execute([:alchemy, :entity, :unknown_type], %{count: 1}, %{
          entity_id: id,
          parent_id: nil,
          owner_plugin: row.owner_plugin,
          type: row.type
        })

        {:error, :unknown_type}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp preflight(repo, id) do
    case repo.query(
           "SELECT type, owner_plugin, quarantined_at::text FROM entities WHERE id = $1::text::uuid",
           [id]
         ) do
      {:ok, %{rows: [[type, owner, quarantine]]}} ->
        {:ok, %{type: type, owner_plugin: owner, quarantined_at: quarantine}}

      {:ok, %{rows: []}} ->
        {:error, :not_found}

      {:error, error} ->
        {:error, {:db, error}}
    end
  end

  defp resolve_type(registry, %{owner_plugin: owner, type: type} = row) do
    PluginRegistry.all(:entity_types, registry)
    |> Enum.find(fn %{key: {plugin, name}} ->
      Atom.to_string(plugin) == owner and Atom.to_string(name) == type
    end)
    |> case do
      nil -> {:unknown_type, row}
      registration -> {:ok, registration}
    end
  end

  defp load_snapshot(repo, registry, id) do
    modules = Enum.map(PluginRegistry.all(:components, registry), & &1.module)
    Store.load(repo, id, modules)
  end

  defp attach(id, registration, snapshot, repo, registry) do
    {max_restarts, max_seconds} = registration.metadata.restart

    case EntitySupervisor.attach(
           id,
           registration.module,
           %{id: id, type: registration.key, components: snapshot.components, parent: nil},
           durable: true,
           repo: repo,
           registry: registry,
           origin: :stored,
           snapshot: snapshot,
           container: registration.metadata.container,
           max_restarts: max_restarts,
           max_seconds: max_seconds
         ) do
      {:error, {:already_attached, ^id}} = error ->
        # Attached by another caller since the first lookup.
        if branch = live_root(id), do: {:ok, branch}, else: error

      result ->
        result
    end
  end
end
