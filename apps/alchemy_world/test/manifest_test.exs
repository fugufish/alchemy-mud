defmodule AlchemyWorld.ManifestTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.PluginRegistry

  defp load_registry(apps) do
    assert {:ok, snapshot} = AlchemyCore.PluginLoader.load(apps)
    table = :"world_manifest_#{System.unique_integer([:positive])}"
    :ets.new(table, [:named_table, :set, :public])

    for registration <- snapshot.registrations do
      true = :ets.insert(table, {{registration.type, registration.key}, registration})
    end

    table
  end

  test "S1 four durable container types and their component registrations load" do
    registry = load_registry([:alchemy_world])

    for type <- [:world, :area, :zone, :room] do
      assert {:ok, registration} = PluginRegistry.fetch(:entity_types, {:world, type}, registry)
      assert registration.owner == :world
      assert registration.metadata.container == true
      assert registration.metadata.persistence == :durable

      expected =
        if type in [:area, :zone],
          do: [:slug, :description, :region_meta],
          else: [:slug, :description]

      assert registration.metadata.components == expected
    end

    for key <- [:slug, :description, :region_meta] do
      assert {:ok, registration} = PluginRegistry.fetch(:components, key, registry)
      assert registration.owner == :world
      assert apply(registration.module, :key, []) == key
      assert apply(registration.module, :persistence, []) == :durable
    end
  end

  test "S2 rooms have the pinned larger restart budget" do
    registry = load_registry([:alchemy_world])

    for type <- [:world, :area, :zone] do
      assert {:ok, registration} = PluginRegistry.fetch(:entity_types, {:world, type}, registry)
      assert registration.metadata.restart == {3, 5}
    end

    assert {:ok, room} = PluginRegistry.fetch(:entity_types, {:world, :room}, registry)
    assert room.metadata.restart == {10, 5}
  end

  test "S11 world and fixture load in either order with independent registrations" do
    for apps <- [
          [:alchemy_world, :alchemy_fixture_plugin],
          [:alchemy_fixture_plugin, :alchemy_world]
        ] do
      registry = load_registry(apps)

      for type <- [:world, :area, :zone, :room] do
        assert {:ok, world} = PluginRegistry.fetch(:entity_types, {:world, type}, registry)
        assert world.owner == :world
      end

      for key <- [:slug, :description, :region_meta] do
        assert {:ok, world} = PluginRegistry.fetch(:components, key, registry)
        assert world.owner == :world
      end

      assert {:ok, fixture} =
               PluginRegistry.fetch(:entity_types, {:fixture_plugin, :fixture}, registry)

      assert fixture.owner == :fixture_plugin
      assert {:ok, health} = PluginRegistry.fetch(:components, :health, registry)
      assert health.owner == :fixture_plugin
    end
  end
end
