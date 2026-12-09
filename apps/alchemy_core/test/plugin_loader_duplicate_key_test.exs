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

defmodule AlchemyCore.CommandDuplicateKeyTest do
  use ExUnit.Case
  alias AlchemyCore.{TestFixtures, TestPluginStartup}

  test "S6 same owner and command name keeps duplicate key failure in loader and boot" do
    TestFixtures.load([:cmd_duplicate])

    assert {:error,
            %{
              reason: {:duplicate_key, :commands},
              key: {:cmd_duplicate, :look},
              plugins: [:cmd_duplicate, :cmd_duplicate]
            }} =
             apply(AlchemyCore.PluginLoader, :load, [[TestFixtures.app(:cmd_duplicate)]])

    TestPluginStartup.with_peer([:cmd_duplicate], fn _peer, result, listener ->
      assert {:error, _} = result
      assert inspect(result) =~ "duplicate_key"
      assert inspect(result) =~ "cmd_duplicate"
      assert inspect(result) =~ "look"
      assert listener == nil
    end)
  end
end
