defmodule AlchemyCore.PluginLoaderCycleTest do
  use ExUnit.Case

  alias AlchemyCore.{TestFixtures, TestPluginStartup}

  test "S3 reports both members of a dependency cycle" do
    TestFixtures.load([:cycle_a, :cycle_b])
    apps = Enum.map([:cycle_a, :cycle_b], &TestFixtures.app/1)
    assert {:error, error} = apply(AlchemyCore.PluginLoader, :load, [apps])
    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert Enum.sort(error.plugins) == [:cycle_a, :cycle_b]
    assert inspect(error) =~ "cycle_a"
    assert inspect(error) =~ "cycle_b"

    TestPluginStartup.with_peer([:cycle_a, :cycle_b], fn _peer, result, listener ->
      assert match?({:error, _}, result)
      assert inspect(result) =~ "cycle_a"
      assert inspect(result) =~ "cycle_b"
      assert listener == nil
    end)
  end
end
