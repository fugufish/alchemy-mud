defmodule AlchemyCore.Entity.Store.Snapshot do
  @moduledoc "A loaded entity and its in-memory component state."

  defstruct [:id, :type, :parent_id, :owner_plugin, :quarantined_at, :components, lock_version: 0]

  @type t :: %__MODULE__{
          id: String.t(),
          type: String.t(),
          parent_id: String.t() | nil,
          owner_plugin: String.t() | nil,
          lock_version: non_neg_integer(),
          quarantined_at: DateTime.t() | nil,
          components: Alchemy.Entity.Components.t()
        }
end

defmodule AlchemyCore.Entity.Store.Error do
  @moduledoc "A stored component that cannot be loaded."

  defexception [:entity_id, :key, :reason]

  @type t :: %__MODULE__{entity_id: String.t(), key: atom() | String.t(), reason: term()}

  @impl true
  def message(%__MODULE__{entity_id: id, key: key, reason: reason}) do
    "cannot load component #{key} for entity #{id}: #{inspect(reason)}"
  end
end

defmodule AlchemyCore.Entity.Store do
  @moduledoc "Persists and loads entity component snapshots using the supplied repo."

  alias Alchemy.Entity.Components
  alias AlchemyCore.Entity.Id
  alias AlchemyCore.Entity.Store.{Error, Snapshot}

  @doc "Inserts an empty entity with an application-generated id."
  @spec insert(module(), map()) :: {:ok, Snapshot.t()} | {:error, {:db, Exception.t()}}
  def insert(repo, attrs) do
    id = Id.generate()
    type = Map.fetch!(attrs, :type)
    parent_id = Map.get(attrs, :parent_id)
    owner_plugin = Map.get(attrs, :owner_plugin)

    case repo.query(
           """
           INSERT INTO entities (id, type, parent_id, owner_plugin, lock_version, quarantined_at)
           VALUES ($1::text::uuid, $2, $3::text::uuid, $4, 0, NULL)
           """,
           [id, type, parent_id, owner_plugin]
         ) do
      {:ok, _} ->
        {:ok,
         %Snapshot{
           id: id,
           type: type,
           parent_id: parent_id,
           owner_plugin: owner_plugin,
           components: Components.new()
         }}

      {:error, error} ->
        {:error, {:db, error}}
    end
  end

  @doc "Loads an entity, upgrading and casting each known component."
  @spec load(module(), String.t(), [module()]) ::
          {:ok, Snapshot.t()} | {:error, Error.t() | :not_found | {:db, Exception.t()}}
  def load(repo, id, modules) do
    with {:ok, id} <- cast_id(id),
         {:ok, entity} <- load_entity(repo, id),
         {:ok, entries} <- load_components(repo, id, modules) do
      {:ok, %{entity | components: Components.restore(entries)}}
    end
  end

  @doc "Saves dirty durable components atomically with an optimistic version check."
  @spec save(module(), Snapshot.t()) ::
          {:ok, Snapshot.t()}
          | {:error, :stale | {:encode, atom(), Exception.t()} | {:db, Exception.t()}}
  def save(repo, %Snapshot{components: components} = snapshot) do
    durable_keys =
      components.dirty
      |> Enum.filter(fn key -> components.modules[key].persistence() == :durable end)
      |> Enum.sort()

    if durable_keys == [] do
      {:ok, %{snapshot | components: clean(components)}}
    else
      case repo.transaction(fn ->
             bump_version(repo, snapshot)
             Enum.each(durable_keys, &save_component(repo, snapshot, &1))
           end) do
        {:ok, _} ->
          {:ok,
           %{snapshot | lock_version: snapshot.lock_version + 1, components: clean(components)}}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  @doc """
  Sets `quarantined_at` on an unquarantined entity and advances its
  `lock_version` in one atomic update. Returns `{:ok, :unchanged}` when the
  row is already quarantined.
  """
  @spec set_quarantine(module(), String.t()) ::
          {:ok, {:set, String.t() | nil} | :unchanged}
          | {:error, :not_found | :conflict | {:db, Exception.t()}}
  def set_quarantine(repo, id) do
    update_quarantine(
      repo,
      id,
      """
      UPDATE entities SET quarantined_at = now(), lock_version = lock_version + 1
      WHERE id = $1::text::uuid AND quarantined_at IS NULL
      RETURNING parent_id::text
      """,
      :set
    )
  end

  @doc """
  Clears `quarantined_at` on a quarantined entity and advances its
  `lock_version` in one atomic update. Returns `{:ok, :unchanged}` when the
  row is not quarantined.
  """
  @spec clear_quarantine(module(), String.t()) ::
          {:ok, {:cleared, String.t() | nil} | :unchanged}
          | {:error, :not_found | :conflict | {:db, Exception.t()}}
  def clear_quarantine(repo, id) do
    update_quarantine(
      repo,
      id,
      """
      UPDATE entities SET quarantined_at = NULL, lock_version = lock_version + 1
      WHERE id = $1::text::uuid AND quarantined_at IS NOT NULL
      RETURNING parent_id::text
      """,
      :cleared
    )
  end

  @quarantine_attempts 3

  defp update_quarantine(repo, id, sql, transition) do
    with {:ok, id} <- cast_id(id) do
      update_quarantine(repo, id, sql, transition, @quarantine_attempts)
    end
  end

  # A zero-row update means the row is missing, already in the target state,
  # or was flipped back between the update and this re-read; only the second
  # is `:unchanged`, and the last is retried.
  defp update_quarantine(repo, id, sql, transition, attempts) do
    case repo.query(sql, [id]) do
      {:ok, %{rows: [[parent_id]]}} ->
        {:ok, {transition, parent_id}}

      {:ok, %{rows: []}} ->
        case load_entity(repo, id) do
          {:ok, %Snapshot{quarantined_at: at}} ->
            cond do
              transition == :set == (at != nil) -> {:ok, :unchanged}
              attempts > 1 -> update_quarantine(repo, id, sql, transition, attempts - 1)
              true -> {:error, :conflict}
            end

          error ->
            error
        end

      {:error, error} ->
        {:error, {:db, error}}
    end
  end

  defp cast_id(id) do
    case Ecto.UUID.cast(id) do
      {:ok, canonical} -> {:ok, canonical}
      :error -> {:error, :not_found}
    end
  end

  defp load_entity(repo, id) do
    case repo.query(
           """
           SELECT id::text, type, parent_id::text, owner_plugin, lock_version,
                  quarantined_at::text
           FROM entities WHERE id = $1::text::uuid
           """,
           [id]
         ) do
      {:ok, %{rows: [[id, type, parent_id, owner_plugin, version, quarantined_at]]}} ->
        {:ok,
         %Snapshot{
           id: id,
           type: type,
           parent_id: parent_id,
           owner_plugin: owner_plugin,
           lock_version: version,
           quarantined_at: parse_time(quarantined_at)
         }}

      {:ok, %{rows: []}} ->
        {:error, :not_found}

      {:error, error} ->
        {:error, {:db, error}}
    end
  end

  defp parse_time(nil), do: nil

  defp parse_time(text) do
    {:ok, datetime, _offset} = DateTime.from_iso8601(text)
    datetime
  end

  defp load_components(repo, id, modules) do
    known = Map.new(modules, fn module -> {Atom.to_string(module.key()), module} end)

    case repo.query(
           """
           SELECT key, schema_version, data::text FROM entity_components
           WHERE entity_id = $1::text::uuid ORDER BY key
           """,
           [id]
         ) do
      {:ok, %{rows: rows}} ->
        Enum.reduce_while(rows, {:ok, []}, fn [key, version, data], {:ok, entries} ->
          case load_component(id, key, version, data, known) do
            {:ok, entry} -> {:cont, {:ok, [entry | entries]}}
            {:error, error} -> {:halt, {:error, error}}
          end
        end)
        |> case do
          {:ok, entries} -> {:ok, Enum.reverse(entries)}
          error -> error
        end

      {:error, error} ->
        {:error, {:db, error}}
    end
  end

  defp load_component(id, key, version, data, known) do
    case Map.fetch(known, key) do
      :error ->
        {:error, %Error{entity_id: id, key: key, reason: :unknown_component}}

      {:ok, module} ->
        if version > module.schema_version() do
          {:error, %Error{entity_id: id, key: module.key(), reason: :future_schema}}
        else
          with {:ok, upgraded} <- upgrade(module, version, JSON.decode!(data)),
               {:ok, cast} <- call_component(fn -> module.cast(upgraded) end) do
            {:ok, {module, cast, version < module.schema_version()}}
          else
            {:error, reason} ->
              {:error, %Error{entity_id: id, key: module.key(), reason: reason}}
          end
        end
    end
  end

  defp upgrade(module, version, data) do
    if version < module.schema_version() do
      with {:ok, next} <- call_component(fn -> module.upgrade(version, data) end) do
        upgrade(module, version + 1, next)
      end
    else
      {:ok, data}
    end
  end

  defp call_component(fun) do
    try do
      fun.()
    rescue
      error -> {:error, error}
    end
  end

  defp bump_version(repo, snapshot) do
    case repo.query(
           """
           UPDATE entities SET lock_version = lock_version + 1
           WHERE id = $1::text::uuid AND lock_version = $2
           """,
           [snapshot.id, snapshot.lock_version]
         ) do
      {:ok, %{num_rows: 1}} -> :ok
      {:ok, %{num_rows: 0}} -> repo.rollback(:stale)
      {:error, error} -> repo.rollback({:db, error})
    end
  end

  defp save_component(repo, snapshot, key) do
    case Map.fetch(snapshot.components.data, key) do
      {:ok, data} ->
        encoded = encode(repo, key, data)
        module = snapshot.components.modules[key]

        query_or_rollback(
          repo,
          """
          INSERT INTO entity_components (entity_id, key, schema_version, data, updated_at)
          VALUES ($1::text::uuid, $2, $3, $4::text::jsonb, $5::text::timestamptz)
          ON CONFLICT (entity_id, key) DO UPDATE
          SET schema_version = EXCLUDED.schema_version, data = EXCLUDED.data,
              updated_at = EXCLUDED.updated_at
          """,
          [
            snapshot.id,
            Atom.to_string(key),
            module.schema_version(),
            encoded,
            DateTime.utc_now() |> DateTime.to_iso8601()
          ]
        )

      :error ->
        query_or_rollback(
          repo,
          "DELETE FROM entity_components WHERE entity_id = $1::text::uuid AND key = $2",
          [snapshot.id, Atom.to_string(key)]
        )
    end
  end

  defp encode(repo, key, data) do
    try do
      JSON.encode!(data)
    rescue
      error -> repo.rollback({:encode, key, error})
    end
  end

  defp query_or_rollback(repo, sql, params) do
    case repo.query(sql, params) do
      {:ok, _} -> :ok
      {:error, error} -> repo.rollback({:db, error})
    end
  end

  defp clean(components) do
    modules =
      Enum.reduce(components.dirty, components.modules, fn key, modules ->
        if Map.has_key?(components.data, key), do: modules, else: Map.delete(modules, key)
      end)

    %{components | modules: modules, dirty: MapSet.new()}
  end
end
