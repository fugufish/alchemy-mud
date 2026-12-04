defmodule AlchemyCore.PluginLoaderDuplicateKeyTest do
  use ExUnit.Case

  alias AlchemyCore.{TestFixtures, TestPluginStartup}

  test "S4 rejects a shared typed key and names both owners" do
    TestFixtures.load([:duplicate_a, :duplicate_b])
    apps = Enum.map([:duplicate_a, :duplicate_b], &TestFixtures.app/1)
    assert {:error, error} = apply(AlchemyCore.PluginLoader, :load, [apps])
    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert Enum.sort(error.plugins) == [:duplicate_a, :duplicate_b]
    assert error.key == :shared

    for name <- ["duplicate_a", "duplicate_b", "shared"] do
      assert inspect(error) =~ name
    end

    TestPluginStartup.with_peer([:duplicate_a, :duplicate_b], fn _peer, result, listener ->
      assert match?({:error, _}, result)
      for name <- ["duplicate_a", "duplicate_b", "shared"], do: assert(inspect(result) =~ name)
      assert listener == nil
    end)
  end
end
