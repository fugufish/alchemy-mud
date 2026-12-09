defmodule AlchemyWorld.RegionMetaTest do
  use ExUnit.Case, async: false

  alias AlchemyWorld.TestHelpers, as: H
  alias AlchemyCore.PluginRegistry

  setup do
    %{opts: H.setup!()}
  end

  test "S10 area and zone region metadata round-trips through the registered component", %{
    opts: opts
  } do
    registry = opts[:registry]
    {:ok, registration} = PluginRegistry.fetch(:components, :region_meta, registry)
    component = registration.module
    assert apply(component, :key, []) == :region_meta

    {:ok, world} = H.spawn(:world, nil, H.payload("root"), opts)

    area_meta = %{
      scope: "coast",
      tags: %{weather: %{wet: true, rain_mm: 12}, season: "spring"}
    }

    zone_meta = %{
      "scope" => "harbor",
      "tags" => %{"clock" => %{"offset" => -7, "active" => false}, "note" => nil}
    }

    {:ok, area} =
      H.spawn(:area, world, Map.put(H.payload("coast"), :region_meta, area_meta), opts)

    {:ok, zone} =
      H.spawn(:zone, area, Map.put(H.payload("harbor"), :region_meta, zone_meta), opts)

    modules = H.component_modules(registry, [:slug, :description, :region_meta])

    expected_area = %{
      scope: "coast",
      tags: %{"weather" => %{"wet" => true, "rain_mm" => 12}, "season" => "spring"}
    }

    expected_zone = %{
      scope: "harbor",
      tags: %{"clock" => %{"offset" => -7, "active" => false}, "note" => nil}
    }

    assert expected_area != expected_zone

    for {id, input, expected} <- [
          {area, area_meta, expected_area},
          {zone, zone_meta, expected_zone}
        ] do
      assert {:ok, ^expected} = apply(component, :cast, [input])
      live = AlchemyCore.EntityHelpers.component_state(id)
      stored = H.stored(id, modules).components |> Alchemy.Entity.Components.state()
      assert live[:region_meta] == expected
      assert stored[:region_meta] == expected
    end
  end
end
