defmodule AlchemyCore.PluginLoaderValidationTest do
  use ExUnit.Case

  alias AlchemyCore.TestFixtures

  test "duplicate manifest IDs are rejected" do
    TestFixtures.load([:a, :duplicate_id])
    apps = Enum.map([:a, :duplicate_id], &TestFixtures.app/1)
    assert {:error, error} = apply(AlchemyCore.PluginLoader, :load, [apps])
    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert :a in error.plugins
  end

  test "malformed manifest data is rejected" do
    TestFixtures.load([:malformed])

    assert {:error, error} =
             apply(AlchemyCore.PluginLoader, :load, [[TestFixtures.app(:malformed)]])

    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert Enum.any?(error.plugins, &(&1 in [:malformed, TestFixtures.app(:malformed)]))
    assert inspect(error) =~ "malformed"
  end

  test "an improper requires list is a malformed manifest" do
    TestFixtures.load([:improper_requires])

    assert {:error, error} =
             apply(AlchemyCore.PluginLoader, :load, [[TestFixtures.app(:improper_requires)]])

    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert match?({:malformed_manifest, _kind}, error.reason)
    assert :improper_requires in error.plugins
  end

  test "an invalid child spec is rejected and names the plugin" do
    TestFixtures.load([:invalid_child])

    assert {:error, error} =
             apply(AlchemyCore.PluginLoader, :load, [[TestFixtures.app(:invalid_child)]])

    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert match?({:invalid_child_spec, _detail}, error.reason)
    assert error.plugins == [:invalid_child]
    assert Exception.message(error) =~ "invalid_child"
  end

  test "a child spec map with an invalid start is rejected and names the plugin" do
    TestFixtures.load([:invalid_child_start])

    assert {:error, error} =
             apply(AlchemyCore.PluginLoader, :load, [[TestFixtures.app(:invalid_child_start)]])

    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert error.reason == {:invalid_child_spec, {:invalid_mfa, :invalid}}
    assert error.plugins == [:invalid_child_start]
    assert Exception.message(error) =~ "invalid_child_start"
  end

  test "a configured application without an app spec is rejected" do
    assert {:error, error} =
             apply(AlchemyCore.PluginLoader, :load, [[:alchemy_fixture_no_app_spec]])

    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert inspect(error) =~ "alchemy_fixture_no_app_spec"
  end
end
