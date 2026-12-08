defmodule AlchemyCore.EntityTypeRegistrationTest do
  use ExUnit.Case

  alias AlchemyCore.{TestFixtures, TestPluginStartup}
  alias AlchemyCore.ComponentFixtures.{Aura, Health}
  alias AlchemyCore.FixtureEntities.SpawnEntity

  @valid TestFixtures.module(:entity_valid)

  defp load(names) do
    TestFixtures.load(names)
    apply(AlchemyCore.PluginLoader, :load, [Enum.map(names, &TestFixtures.app/1)])
  end

  defp assert_invalid_entity_type(name, key) do
    assert {:error, error} = load([name])
    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert {:invalid_entity_type, detail} = error.reason
    assert error.plugins == [name]
    assert error.key == key
    assert Exception.message(error) =~ Atom.to_string(name)
    detail
  end

  test "S1 a valid entity type and its components are installed in the registry" do
    durable = @valid.durable_key()
    transient = @valid.transient_key()

    TestPluginStartup.with_peer([:entity_valid], fn peer, result, listener ->
      assert {:ok, _} = result
      assert is_pid(listener)

      assert {:ok, entity_type} =
               :peer.call(peer, AlchemyCore.PluginRegistry, :fetch, [:entity_types, durable])

      assert entity_type.owner == :entity_valid
      assert entity_type.module == SpawnEntity
      assert entity_type.metadata == @valid.durable_metadata()

      assert {:ok, transient_type} =
               :peer.call(peer, AlchemyCore.PluginRegistry, :fetch, [:entity_types, transient])

      assert transient_type.owner == :entity_valid
      assert transient_type.metadata.persistence == :transient

      for {key, module} <- [health: Health, aura: Aura] do
        assert {:ok, component} =
                 :peer.call(peer, AlchemyCore.PluginRegistry, :fetch, [:components, key])

        assert component.owner == :entity_valid
        assert component.module == module
      end
    end)
  end

  test "S2 an entity type key that is not {owner, name} is rejected" do
    assert {:invalid_key, :goblin} = assert_invalid_entity_type(:entity_bad_key, :goblin)

    bad_name = {:entity_bad_name, "goblin"}
    assert {:invalid_key, ^bad_name} = assert_invalid_entity_type(:entity_bad_name, bad_name)

    wrong_owner = {:someone_else, :goblin}

    assert {:invalid_key, ^wrong_owner} =
             assert_invalid_entity_type(:entity_wrong_owner, wrong_owner)
  end

  test "S3 an entity type module without the Alchemy.Entity callbacks is rejected" do
    key = {:entity_no_callbacks, :hollow}
    assert {:missing_callbacks, missing} = assert_invalid_entity_type(:entity_no_callbacks, key)
    assert Enum.sort(missing) == [handle_event: 2, init: 1, terminate: 2]

    key = {:entity_missing_terminate, :partial}

    assert {:missing_callbacks, [terminate: 2]} =
             assert_invalid_entity_type(:entity_missing_terminate, key)
  end

  test "an entity type with a non-atom module reports its plugin and key" do
    key = {:entity_non_atom_module, :thing}

    assert {:invalid_module, "not_a_module"} =
             assert_invalid_entity_type(:entity_non_atom_module, key)

    assert {:error, error} = load([:entity_non_atom_module])
    assert Exception.message(error) =~ inspect(key)
  end

  test "S4 entity type metadata with an unknown key is rejected" do
    key = {:entity_bad_metadata, :thing}

    assert {:unknown_metadata_key, :bogus} =
             assert_invalid_entity_type(:entity_bad_metadata, key)
  end

  test "S5 entity type persistence must be :durable or :transient" do
    key = {:entity_bad_persistence, :thing}

    assert {:invalid_persistence, :forever} =
             assert_invalid_entity_type(:entity_bad_persistence, key)

    # persistence is required.
    assert_invalid_entity_type(:entity_no_persistence, {:entity_no_persistence, :thing})
  end

  test "S6 entity type restart must be a tuple of two non-negative integers" do
    for {name, value} <- [
          entity_bad_restart_negative: {3, -1},
          entity_bad_restart_atoms: {:a, :b},
          entity_bad_restart_integer: 3
        ] do
      assert {:invalid_restart, ^value} = assert_invalid_entity_type(name, {name, :thing})
    end
  end

  test "S7 an invalid entity type stops startup before the listener opens" do
    for invalid <- [
          :entity_bad_key,
          :entity_no_callbacks,
          :entity_bad_metadata,
          :entity_bad_persistence,
          :entity_bad_restart_negative
        ] do
      TestPluginStartup.with_peer([:entity_valid, invalid], fn _peer, result, listener ->
        assert {:error, _} = result
        assert inspect(result) =~ "invalid_entity_type"
        assert inspect(result) =~ Atom.to_string(invalid)
        assert listener == nil
      end)
    end
  end

  test "S8 a default component that no plugin registers is rejected naming both keys" do
    type_key = {:entity_unknown_component, :thing}

    assert {:unknown_component, ^type_key, :unregistered_component} =
             assert_invalid_entity_type(:entity_unknown_component, type_key)

    assert {:error, error} = load([:entity_unknown_component])
    assert Exception.message(error) =~ inspect(type_key)
    assert Exception.message(error) =~ "unregistered_component"
  end

  test "S8 default components resolve against every configured plugin, in any order" do
    # entity_cross_ref does not require component_provider.
    assert {:ok, snapshot} = load([:entity_cross_ref, :component_provider])
    assert {:ok, _snapshot} = load([:component_provider, :entity_cross_ref])

    assert Enum.any?(snapshot.registrations, fn registration ->
             registration.type == :entity_types and
               registration.key == {:entity_cross_ref, :thing}
           end)
  end
end
