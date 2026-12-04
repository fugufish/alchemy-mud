defmodule AlchemyCore.PluginLoaderMissingDependencyTest do
  use ExUnit.Case

  alias AlchemyCore.{TestFixtures, TestPluginStartup}

  test "S2 rejects an unconfigured required plugin before the listener" do
    TestFixtures.load([:missing])

    assert {:error, error} =
             apply(AlchemyCore.PluginLoader, :load, [[TestFixtures.app(:missing)]])

    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert :missing in error.plugins
    assert :absent_plugin in error.plugins
    assert inspect(error) =~ "missing"
    assert inspect(error) =~ "absent_plugin"

    TestPluginStartup.with_peer([:missing], fn _peer, result, listener ->
      assert match?({:error, _}, result)
      assert inspect(result) =~ "missing"
      assert inspect(result) =~ "absent_plugin"
      assert listener == nil
    end)
  end
end
