defmodule AlchemyCore.Entity.Store.Query do
  @moduledoc """
  Explicit Postgres fallback queries over saved entities, using the supplied repo.

  These queries read the `entities` and `entity_components` tables directly, so
  they can find entities that are not currently loaded. The fallback is explicit:
  `AlchemyCore.Entity.Index` never consults it, and callers must choose to run it.

  Limits:

    * Results reflect the last save. Transient components and unsaved writes on
      live entities are not included.
    * Quarantined entities are included.
    * Results are ids only. To read component values, ask the entity or load it.
  """

  @doc "Returns the ids of saved entities that have the component `key`."
  @spec with_component(module(), atom()) :: {:ok, [String.t()]} | {:error, {:db, Exception.t()}}
  def with_component(repo, key) when is_atom(key), do: with_components(repo, [key])

  @doc "Returns the ids of saved entities that have every component in `keys`."
  @spec with_components(module(), [atom(), ...]) ::
          {:ok, [String.t()]} | {:error, {:db, Exception.t()}}
  def with_components(_repo, []) do
    raise ArgumentError, "with_components/2 requires at least one component key"
  end

  def with_components(repo, keys) when is_list(keys) do
    keys = keys |> Enum.map(&Atom.to_string/1) |> Enum.uniq()

    run(
      repo,
      """
      SELECT entity_id::text FROM entity_components
      WHERE key = ANY($1::text[])
      GROUP BY entity_id
      HAVING count(DISTINCT key) = $2::bigint
      ORDER BY entity_id
      """,
      [keys, length(keys)]
    )
  end

  @doc "Returns the ids of saved entities whose parent is `parent_id`."
  @spec children_of(module(), String.t()) :: {:ok, [String.t()]} | {:error, {:db, Exception.t()}}
  def children_of(repo, parent_id) do
    case Ecto.UUID.cast(parent_id) do
      {:ok, parent_id} ->
        run(
          repo,
          "SELECT id::text FROM entities WHERE parent_id = $1::text::uuid ORDER BY id",
          [parent_id]
        )

      :error ->
        {:ok, []}
    end
  end

  defp run(repo, sql, params) do
    case repo.query(sql, params) do
      {:ok, %{rows: rows}} -> {:ok, Enum.map(rows, fn [id] -> id end)}
      {:error, error} -> {:error, {:db, error}}
    end
  end
end
