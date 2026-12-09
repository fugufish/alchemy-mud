defmodule AlchemyWorld.Hierarchy do
  @moduledoc """
  Strict `world -> area -> zone -> room` parent rules.

  `check_parent/3` reads the parent's persisted `owner_plugin` and `type`
  from the `entities` row. It never infers a type from a live process or
  from container metadata. A world must have no parent. Every other type
  needs a persisted parent of the exact type above it.

  Rejections return `{:error, {:invalid_parent, expected, actual}}`:

    * `expected` is the required parent type atom, or `nil` for a world.
    * `actual` is `:missing` for a `nil`, malformed, or absent parent id.
      A malformed id is rejected without a query.
    * `actual` is the parent's type atom when it is another world type.
    * `actual` is the stored `{owner_plugin, type}` strings when the parent
      belongs to another plugin.

  This check runs as a separate read before core spawn. Core still checks
  inside its own transaction that the parent row exists.
  """

  @types [:world, :area, :zone, :room]
  @parent_types %{world: nil, area: :world, zone: :area, room: :zone}
  @stored_types Map.new(@types, &{Atom.to_string(&1), &1})

  @doc "Returns the four world type atoms."
  @spec types() :: [atom()]
  def types, do: @types

  @doc "Returns `true` when `type` is a world hierarchy type."
  @spec type?(term()) :: boolean()
  def type?(type), do: type in @types

  @doc "Returns the required parent type for `type`, or `nil` for a world."
  @spec expected_parent(atom()) :: atom() | nil
  def expected_parent(type), do: Map.fetch!(@parent_types, type)

  @doc """
  Checks that `parent` is a legal parent for `type` using `repo`.

  Returns `{:ok, parent}` with the parent id in canonical lowercase form
  (`nil` for a world), an `{:invalid_parent, ...}` error described on this
  module, or `{:error, {:db, error}}` when the read fails. Pass the returned
  id on, because core matches live parents by exact string.
  """
  @spec check_parent(module(), atom(), term()) :: {:ok, String.t() | nil} | {:error, term()}
  def check_parent(_repo, :world, nil), do: {:ok, nil}

  def check_parent(repo, type, parent) do
    expected = expected_parent(type)

    with {:ok, id, actual} <- parent_type(repo, parent) do
      if expected != nil and actual == expected do
        {:ok, id}
      else
        {:error, {:invalid_parent, expected, actual}}
      end
    end
  end

  defp parent_type(_repo, nil), do: {:ok, nil, :missing}

  defp parent_type(repo, parent) when is_binary(parent) and byte_size(parent) == 36 do
    case Ecto.UUID.cast(parent) do
      {:ok, id} -> read_parent(repo, id)
      :error -> {:ok, nil, :missing}
    end
  end

  defp parent_type(_repo, _parent), do: {:ok, nil, :missing}

  defp read_parent(repo, id) do
    case repo.query("SELECT owner_plugin, type FROM entities WHERE id = $1::text::uuid", [id]) do
      {:ok, %{rows: [["world", type]]}} when is_map_key(@stored_types, type) ->
        {:ok, id, Map.fetch!(@stored_types, type)}

      {:ok, %{rows: [[owner, type]]}} ->
        {:ok, id, {owner, type}}

      {:ok, %{rows: []}} ->
        {:ok, id, :missing}

      {:error, error} ->
        {:error, {:db, error}}
    end
  end
end
