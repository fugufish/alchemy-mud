defmodule AlchemyCore.ComponentRegistrationTest do
  use ExUnit.Case

  alias AlchemyCore.{TestFixtures, TestPluginStartup}

  defp load(names) do
    TestFixtures.load(names)
    apply(AlchemyCore.PluginLoader, :load, [Enum.map(names, &TestFixtures.app/1)])
  end

  defp assert_invalid_component(name, key) do
    assert {:error, error} = load([name])
    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert {:invalid_component, detail} = error.reason
    assert error.plugins == [name]
    assert error.key == key

    message = Exception.message(error)
    assert message =~ Atom.to_string(name)
    assert message =~ inspect(key)
    detail
  end

  test "S9 a component module without the Alchemy.Component callbacks is rejected" do
    assert {:missing_callbacks, missing} =
             assert_invalid_component(:component_no_callbacks, :hollow)

    assert Enum.sort(missing) ==
             Enum.sort(cast: 1, key: 0, persistence: 0, schema_version: 0, upgrade: 2)

    TestPluginStartup.with_peer([:component_no_callbacks], fn _peer, result, listener ->
      assert {:error, _} = result
      assert inspect(result) =~ "component_no_callbacks"
      assert listener == nil
    end)
  end

  test "a component with a non-atom module reports its plugin and key" do
    assert {:invalid_module, "not_a_module"} =
             assert_invalid_component(:component_non_atom_module, :hollow)
  end

  test "S9 a component key must equal its module's key/0" do
    assert_invalid_component(:component_key_mismatch, :not_health)
  end

  test "S9 a raising component callback is reported, not crashed on" do
    assert_invalid_component(:component_raising, :raising)
  end

  test "S10 two plugins registering the same component key are rejected" do
    assert {:error, error} = load([:component_dup_a, :component_dup_b])
    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert error.reason == {:duplicate_key, :components}
    assert Enum.sort(error.plugins) == [:component_dup_a, :component_dup_b]
    assert error.key == :health

    for name <- ["component_dup_a", "component_dup_b", "health"] do
      assert Exception.message(error) =~ name
    end
  end
end
