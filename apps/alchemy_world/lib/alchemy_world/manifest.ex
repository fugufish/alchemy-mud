defmodule AlchemyWorld.Manifest do
  @moduledoc """
  Durable world, area, zone, and room types.

  The manifest id is `:world`. All four types are durable containers. World,
  area, and zone use the ordinary `{3, 5}` restart budget. Rooms use
  `{10, 5}` so a burst of room failures is less likely to evict occupants.
  That budget is static per type. `:slug` and `:description` are registered
  on every type. `:region_meta` is registered on area and zone only. This
  plugin starts no children and does not register `:exits`.
  """

  @behaviour Alchemy.Plugin

  @hierarchy [
    {:world, [:slug, :description], {3, 5}},
    {:area, [:slug, :description, :region_meta], {3, 5}},
    {:zone, [:slug, :description, :region_meta], {3, 5}},
    {:room, [:slug, :description], {10, 5}}
  ]

  @components [
    {:slug, AlchemyWorld.Component.Slug},
    {:description, AlchemyWorld.Component.Description},
    {:region_meta, AlchemyWorld.Component.RegionMeta}
  ]

  @impl true
  def manifest do
    %Alchemy.Plugin.Manifest{
      id: :world,
      version: "0.1.0",
      contract_version: Alchemy.Plugin.contract_version(),
      registrations: Enum.map(@hierarchy, &entity_type/1) ++ Enum.map(@components, &component/1)
    }
  end

  defp entity_type({name, components, restart}) do
    %Alchemy.Plugin.Registration{
      type: :entity_types,
      key: {:world, name},
      owner: :world,
      module: AlchemyWorld.Entity,
      contract_version: Alchemy.Plugin.contract_version(),
      metadata: %{
        container: true,
        components: components,
        persistence: :durable,
        restart: restart
      }
    }
  end

  defp component({key, module}) do
    %Alchemy.Plugin.Registration{
      type: :components,
      key: key,
      owner: :world,
      module: module,
      contract_version: Alchemy.Plugin.contract_version(),
      metadata: %{}
    }
  end
end
