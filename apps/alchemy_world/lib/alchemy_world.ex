defmodule AlchemyWorld do
  @moduledoc """
  Spawn API for the world hierarchy plugin.

  `spawn/4` accepts only `:world`, `:area`, `:zone` and `:room`. It checks,
  in order, the type, the required slug and the exact parent type before it
  calls `Alchemy.Entity.Spawn.spawn/4`. A rejected call makes no write and
  attaches no branch. Core then casts, inserts, saves and attaches the
  entity, and its errors are returned unchanged.

  `components` is a map such as:

      %{
        slug: %{value: "harbor"},
        description: %{name: "Harbor", long_text: "..."},
        region_meta: %{scope: "coast", tags: %{}}
      }

  `:region_meta` is registered on area and zone only. Optional components
  may be omitted.

  Errors raised before core:

    * `{:error, {:unknown_entity_type, type}}` for any other type.
    * `{:error, {:component_cast, :slug, reason}}` when the slug is missing
      or invalid, or `components` is not a map. This is the same shape core
      returns for a slug cast failure.
    * `{:error, {:invalid_parent, expected, actual}}`, described on
      `AlchemyWorld.Hierarchy`.

  `opts` accepts `registry:` and `repo:` (default `Alchemy.Repo`). Both are
  passed to core, and `repo:` is also used for the parent read.

  Calling core spawn directly with a `{:world, type}` key still rejects a
  missing slug, but it does not enforce the parent type.
  """

  alias AlchemyWorld.Component.Slug
  alias AlchemyWorld.Hierarchy

  @doc """
  Spawns a world hierarchy entity of `type` under `parent`.

  `parent` is `nil` for a world and an entity id for every other type.
  Returns `{:ok, id}` or an error described on this module.
  """
  @spec spawn(atom(), String.t() | nil, map(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def spawn(type, parent, components, opts \\ []) do
    repo = Keyword.get(opts, :repo, Alchemy.Repo)

    with :ok <- check_type(type),
         :ok <- check_slug(components),
         {:ok, parent} <- Hierarchy.check_parent(repo, type, parent) do
      Alchemy.Entity.Spawn.spawn({:world, type}, parent, components, opts)
    end
  end

  defp check_type(type) do
    if Hierarchy.type?(type), do: :ok, else: {:error, {:unknown_entity_type, type}}
  end

  defp check_slug(components) do
    data = if is_map(components), do: Map.get(components, :slug, %{}), else: components

    case Slug.cast(data) do
      {:ok, _slug} -> :ok
      {:error, reason} -> {:error, {:component_cast, :slug, reason}}
    end
  end
end
