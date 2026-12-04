defmodule AlchemyCore.PluginLoaderContractVersionTest do
  use ExUnit.Case

  alias AlchemyCore.{TestFixtures, TestPluginStartup}

  test "S5 incompatible contract aborts plugin stage before listener startup" do
    TestFixtures.load([:bad_version])
    version = apply(Alchemy.Plugin, :contract_version, [])
    assert is_integer(version) and version > 0

    assert {:error, error} =
             apply(AlchemyCore.PluginLoader, :load, [[TestFixtures.app(:bad_version)]])

    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert :bad_version in error.plugins
    assert inspect(error) =~ "bad_version"
    assert inspect(error) =~ Integer.to_string(version + 1)

    TestPluginStartup.with_peer([:bad_version], fn _peer, result, listener ->
      assert {:error,
              {:alchemy_core,
               {{:shutdown, {:failed_to_start_child, AlchemyCore.PluginSupervisor, _}}, _}}} =
               result

      assert inspect(result) =~ "bad_version"
      assert listener == nil
    end)
  end
end
