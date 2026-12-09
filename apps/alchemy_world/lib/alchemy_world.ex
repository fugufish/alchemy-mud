defmodule AlchemyWorld do
  @moduledoc """
  Spawn API for the world hierarchy plugin.

  `spawn/4` accepts only `:world`, `:area`, `:zone` and `:room`. It checks,
  in order, the type, the supplied component keys, the required slug and the
  exact parent type before it calls `Alchemy.Entity.Spawn.spawn/4`. A rejected call makes no write and
  attaches no branch. Core then casts, inserts, saves and attaches the
  entity, and its errors are returned unchanged.

  `components` is a map such as:

      %{
        slug: %{value: "harbor"},
        description: %{name: "Harbor", long_text: "..."},
        region_meta: %{scope: "coast", tags: %{}}
      }

  `:region_meta` is registered on area and zone only. Optional components
  may be omitted. Top-level component keys must be atoms; fields inside a
  component accept atom or string keys.

  Errors raised before core:

    * `{:error, {:unknown_entity_type, {:world, type}}}` for any other type,
      or when the type is not in the selected registry.
    * `{:error, {:unknown_component, {:world, type}, key}}` for a supplied
      key that is not in the type's registered component list. A string
      top-level key is always unknown.
    * `{:error, {:component_cast, :slug, reason}}` when the slug is missing
      or invalid, or `components` is not a map. This is the same shape core
      returns for a slug cast failure.
    * `{:error, {:invalid_parent, expected, actual}}`, described on
      `AlchemyWorld.Hierarchy`.
    * `{:error, {:db, error}}` when the parent read fails.

  `opts` accepts `registry:` and `repo:` (default `Alchemy.Repo`). Both are
  passed to core, and `repo:` is also used for the parent read.

  Calling core spawn directly with a `{:world, type}` key still rejects a
  missing slug, but it does not enforce the parent type.
  """

  alias AlchemyCore.PluginRegistry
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
    registry = Keyword.get(opts, :registry, PluginRegistry.table_name())

    with {:ok, registration} <- fetch_type(registry, type),
         :ok <- check_component_keys(type, registration, components),
         :ok <- check_slug(components),
         {:ok, parent} <- Hierarchy.check_parent(repo, type, parent) do
      Alchemy.Entity.Spawn.spawn({:world, type}, parent, components, opts)
    end
  end

  defp fetch_type(registry, type) do
    with true <- Hierarchy.type?(type),
         {:ok, registration} <- PluginRegistry.fetch(:entity_types, {:world, type}, registry) do
      {:ok, registration}
    else
      _ -> {:error, {:unknown_entity_type, {:world, type}}}
    end
  end

  # Core casts supplied keys without checking them against the type's list.
  defp check_component_keys(type, registration, components) when is_map(components) do
    allowed = registration.metadata.components

    case components |> Map.keys() |> Enum.find(&(&1 not in allowed)) do
      nil -> :ok
      key -> {:error, {:unknown_component, {:world, type}, key}}
    end
  end

  defp check_component_keys(_type, _registration, _components), do: :ok

  defp check_slug(components) do
    data = if is_map(components), do: Map.get(components, :slug, %{}), else: components

    case Slug.cast(data) do
      {:ok, _slug} -> :ok
      {:error, reason} -> {:error, {:component_cast, :slug, reason}}
    end
  end
end
