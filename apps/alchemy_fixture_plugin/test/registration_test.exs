defmodule AlchemyFixturePlugin.RegistrationTest do
  # S16: the fixture plugin publishes an entity type and its component at
  # the bumped contract version, and they load end to end.
  use ExUnit.Case, async: true

  @contract_version 2

  test "S16 the contract version is bumped and the fixture manifest loads" do
    assert Alchemy.Plugin.contract_version() == @contract_version

    manifest = AlchemyFixturePlugin.Manifest.manifest()
    assert manifest.contract_version == @contract_version

    assert [entity_type] = Enum.filter(manifest.registrations, &(&1.type == :entity_types))
    assert [component] = Enum.filter(manifest.registrations, &(&1.type == :components))

    assert {:fixture_plugin, name} = entity_type.key
    assert is_atom(name)
    assert entity_type.owner == :fixture_plugin
    assert entity_type.contract_version == @contract_version
    assert entity_type.metadata.persistence in [:durable, :transient]
    assert component.key in entity_type.metadata.components

    assert component.owner == :fixture_plugin
    assert component.contract_version == @contract_version
    assert component.module.key() == component.key

    assert {:ok, snapshot} = AlchemyCore.PluginLoader.load([:alchemy_fixture_plugin])
    assert snapshot.ids == [:fixture_plugin]
    loaded = Enum.map(snapshot.registrations, &{&1.type, &1.key})
    assert {:entity_types, entity_type.key} in loaded
    assert {:components, component.key} in loaded
  end
end
