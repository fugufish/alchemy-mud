defmodule Alchemy.Entity.Spawn do
  @moduledoc """
  Spawns a registered entity type into a running branch.

  `spawn/4` takes a type key, a parent id (`nil` for a root), a map of
  component key to raw data, and options. `registry:` selects the ETS table
  read by `AlchemyCore.PluginRegistry.fetch/3` (default
  `AlchemyCore.PluginRegistry.table_name/0`). `repo:` is the repository used
  for a durable insert and save (default `Alchemy.Repo`). `spawn/3` calls
  `spawn/4` with those defaults.

  The type key is a registered `{owner, name}`. A durable row stores
  `owner_plugin` as `Atom.to_string(owner)` and `type` as
  `Atom.to_string(name)`. Component keys use the store's string form.

  ## Cast before any id or row

  Default component keys from the type metadata are merged with the supplied
  map. Supplied values win. A default key with no supplied data is cast from
  `%{}`. Every component module is resolved from the selected registry, then
  each one is cast exactly once through `Alchemy.Entity.Components.put/3`,
  before an id is generated or a row is written. These failures create no
  id, branch, or row:

    * `{:error, {:unknown_entity_type, type_key}}` when the type is not
      registered.
    * `{:error, {:unknown_component, type_key, key}}` when a supplied or
      default component key is not registered.
    * `{:error, {:component_cast, key, reason}}` when that component's
      `cast/1` rejects the merged data. `reason` is the cast error.

  ## Persistence

  A `:transient` type is not persisted, even when it carries a durable
  component. Its id is a UUIDv7 from `AlchemyCore.Entity.Id`, and only the
  branch is started.

  A `:durable` type runs `AlchemyCore.Entity.Store.insert/2` and then
  `AlchemyCore.Entity.Store.save/2` inside one outer `repo.transaction/1`.
  A non-nil parent must already have an `entities` row. If it does not,
  spawn returns `{:error, {:parent_not_persisted, parent}}` before inserting
  a row or attaching a branch. Transient spawns do not query the database for
  their parent; they pass it directly to attach.

  The snapshot's components are the already-cast
  `%Alchemy.Entity.Components{}`. `save/2` writes only dirty durable
  components. If `save/2` or `AlchemyCore.EntitySupervisor.attach/4` returns
  `{:error, reason}`, the transaction rolls back with that reason. The
  branch is attached before the transaction commits, so the entity is briefly
  live while its rows are uncommitted. `init/1` must not read those rows. If
  the commit fails after a successful attach, the branch is detached before
  the error is returned.

  Do not call `spawn/4` for a durable type inside a caller's own
  `repo.transaction/1`. The nested transaction does not commit, so if the
  caller's transaction later rolls back, the branch stays live with no row.

  ## Attach data

  The entity module receives:

      %{id: id, type: type_key, components: cast_state, parent: parent}

  `type` here is the `{owner, name}` key, not the stored string. `components`
  is the cast state from before save. Every attach passes `container:` from
  the type metadata, plus `max_restarts` and `max_seconds` from metadata
  `restart`. `parent:` is passed only when the parent is non-nil.
  """

  alias Alchemy.Entity.Components
  alias AlchemyCore.Entity.Id
  alias AlchemyCore.Entity.Store
  alias AlchemyCore.EntitySupervisor
  alias AlchemyCore.PluginRegistry

  @type error ::
          {:unknown_entity_type, term()}
          | {:unknown_component, term(), atom()}
          | {:component_cast, atom(), term()}
          | {:parent_not_persisted, term()}
          | term()

  @doc """
  Spawns `type_key` using the production registry and `Alchemy.Repo`.

  `parent` is an entity id, or `nil` for a root. `components` maps each
  component key to the raw map passed to that component's `cast/1`.
  """
  @spec spawn(term(), term() | nil, map()) :: {:ok, String.t()} | {:error, error()}
  def spawn(type_key, parent, components) when is_map(components) do
    spawn(type_key, parent, components, [])
  end

  @doc """
  Spawns `type_key` under `parent` with `components` and `opts`.

  `opts` accepts `registry:` and `repo:`. Other spawn behaviour is documented
  on this module.
  """
  @spec spawn(term(), term() | nil, map(), keyword()) :: {:ok, String.t()} | {:error, error()}
  def spawn(type_key, parent, components, opts) when is_map(components) and is_list(opts) do
    registry = Keyword.get(opts, :registry, PluginRegistry.table_name())
    repo = Keyword.get(opts, :repo, Alchemy.Repo)

    with {:ok, registration} <- fetch_type(registry, type_key),
         {:ok, cast_state} <- cast_components(registry, type_key, registration, components) do
      case registration.metadata.persistence do
        :durable -> persist_and_attach(repo, registry, registration, type_key, parent, cast_state)
        :transient -> start_transient(registration, type_key, parent, cast_state)
      end
    end
  end

  defp fetch_type(registry, type_key) do
    case PluginRegistry.fetch(:entity_types, type_key, registry) do
      {:ok, registration} -> {:ok, registration}
      :error -> {:error, {:unknown_entity_type, type_key}}
    end
  end

  defp cast_components(registry, type_key, registration, supplied) do
    merged =
      registration.metadata.components
      |> Map.new(&{&1, %{}})
      |> Map.merge(supplied)

    with {:ok, modules} <- resolve_modules(registry, type_key, merged) do
      cast_merged(modules, merged)
    end
  end

  defp resolve_modules(registry, type_key, merged) do
    Enum.reduce_while(merged, {:ok, %{}}, fn {key, _data}, {:ok, modules} ->
      case PluginRegistry.fetch(:components, key, registry) do
        {:ok, registration} ->
          {:cont, {:ok, Map.put(modules, key, registration.module)}}

        :error ->
          {:halt, {:error, {:unknown_component, type_key, key}}}
      end
    end)
  end

  defp cast_merged(modules, merged) do
    Enum.reduce_while(merged, {:ok, Components.new()}, fn {key, data}, {:ok, state} ->
      case Components.put(state, Map.fetch!(modules, key), data) do
        {:ok, state} -> {:cont, {:ok, state}}
        {:error, reason} -> {:halt, {:error, {:component_cast, key, reason}}}
      end
    end)
  end

  defp persist_and_attach(repo, registry, registration, type_key, parent, cast_state) do
    {owner, name} = type_key

    attrs = %{
      type: Atom.to_string(name),
      owner_plugin: Atom.to_string(owner),
      parent_id: parent
    }

    # Set only after attach succeeds. Commit failure returns an error that
    # does not include the id, so the after clause can still detach it.
    attached = make_ref()

    try do
      case repo.transaction(fn ->
             with :ok <- ensure_persisted_parent(repo, parent),
                  {:ok, snapshot} <- Store.insert(repo, attrs),
                  snapshot = %{snapshot | components: cast_state},
                  {:ok, saved} <- Store.save(repo, snapshot),
                  {:ok, _pid} <-
                    attach(saved.id, registration, type_key, parent, saved.components,
                      durable: true,
                      repo: repo,
                      registry: registry,
                      origin: :spawn_first,
                      snapshot: saved
                    ) do
               Process.put(attached, snapshot.id)
               snapshot.id
             else
               {:error, reason} -> repo.rollback(reason)
             end
           end) do
        {:ok, id} ->
          Process.delete(attached)
          {:ok, id}

        {:error, reason} ->
          {:error, reason}
      end
    after
      detach_attached(attached)
    end
  end

  defp ensure_persisted_parent(_repo, nil), do: :ok

  defp ensure_persisted_parent(repo, parent) do
    case repo.query("SELECT 1 FROM entities WHERE id = $1::text::uuid", [parent]) do
      {:ok, %{rows: [[1]]}} -> :ok
      {:ok, %{rows: []}} -> {:error, {:parent_not_persisted, parent}}
      {:error, error} -> {:error, {:db, error}}
    end
  end

  defp start_transient(registration, type_key, parent, cast_state) do
    id = Id.generate()

    case attach(id, registration, type_key, parent, cast_state) do
      {:ok, _pid} -> {:ok, id}
      {:error, reason} -> {:error, reason}
    end
  end

  defp attach(id, registration, type_key, parent, cast_state, durable_opts \\ []) do
    {max_restarts, max_seconds} = registration.metadata.restart

    opts = [
      container: registration.metadata.container,
      max_restarts: max_restarts,
      max_seconds: max_seconds
    ]

    opts = durable_opts ++ if(is_nil(parent), do: opts, else: [{:parent, parent} | opts])

    EntitySupervisor.attach(
      id,
      registration.module,
      %{id: id, type: type_key, components: cast_state, parent: parent},
      opts
    )
  end

  defp detach_attached(attached) do
    case Process.delete(attached) do
      id when is_binary(id) -> EntitySupervisor.detach(id)
      _other -> :ok
    end
  end
end
