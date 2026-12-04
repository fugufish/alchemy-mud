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

  test "a configured application without an app spec is rejected" do
    assert {:error, error} =
             apply(AlchemyCore.PluginLoader, :load, [[:alchemy_fixture_no_app_spec]])

    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert inspect(error) =~ "alchemy_fixture_no_app_spec"
  end
end
