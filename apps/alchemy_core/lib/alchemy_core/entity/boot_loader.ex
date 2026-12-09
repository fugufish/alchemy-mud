defmodule AlchemyCore.Entity.BootLoader do
  @moduledoc "Attaches the configured saved world after plugin registrations are installed."

  use GenServer

  alias AlchemyCore.Entity.Store
  alias AlchemyCore.EntitySupervisor
  alias AlchemyCore.PluginRegistry

  def start_link(opts) do
    opts = Keyword.merge(Application.get_env(:alchemy_core, __MODULE__, []), opts)
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  def load(world_id, opts \\ []),
    do: GenServer.call(__MODULE__, {:load, world_id, opts}, :infinity)

  @impl true
  def init(opts) do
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
      {other, _, _} when other != id ->
        {:reply, {:error, {:already_monitoring, other}}, state}

      _ ->
        repo = Keyword.get(opts, :repo, state.repo)
        registry = Keyword.get(opts, :registry, state.registry)
        {result, state} = load_world(id, repo, registry, state)
        {:reply, result, state}
    end
  end

  @impl true
  def handle_info({:DOWN, ref, :process, pid, _reason}, %{monitored: {_, pid, ref}} = state) do
    {:noreply, %{state | monitored: nil}}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp load_world(id, repo, registry, state) do
    with {:ok, row} <- preflight(repo, id),
         true <- row.quarantined_at == nil,
         {:ok, registration} <- resolve_type(registry, row),
         {:ok, snapshot} <- load_snapshot(repo, registry, id),
         {:ok, branch} <- attach(id, registration, snapshot, repo, registry) do
      monitored =
        case state.monitored do
          {^id, ^branch, ref} -> {id, branch, ref}
          _ -> {id, branch, Process.monitor(branch)}
        end

      {{:ok, branch}, %{state | monitored: monitored}}
    else
      false ->
        {{:error, :quarantined}, state}

      {:unknown_type, row} ->
        :telemetry.execute([:alchemy, :entity, :unknown_type], %{count: 1}, %{
          entity_id: id,
          parent_id: nil,
          owner_plugin: row.owner_plugin,
          type: row.type
        })

        {{:error, :unknown_type}, state}

      {:error, reason} ->
        {{:error, reason}, state}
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
    case Registry.lookup(AlchemyCore.Registry, {AlchemyCore.Entity.Branch, id}) do
      [{pid, %{parent: nil}}] ->
        {:ok, pid}

      _ ->
        {max_restarts, max_seconds} = registration.metadata.restart

        EntitySupervisor.attach(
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
        )
    end
  end
end
