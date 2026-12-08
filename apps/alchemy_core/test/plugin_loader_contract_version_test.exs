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

  # Version 1 is the contract published before :components registrations.
  # Keep this a literal: it must not follow Alchemy.Plugin.contract_version/0.
  @previous_contract_version 1

  test "S11 a manifest declaring the previous contract version is rejected" do
    TestFixtures.load([:old_version])
    manifest = TestFixtures.module(:old_version).manifest()
    assert manifest.contract_version == @previous_contract_version

    assert {:error, error} =
             apply(AlchemyCore.PluginLoader, :load, [[TestFixtures.app(:old_version)]])

    assert error.__struct__ == AlchemyCore.PluginLoader.Error

    assert {:contract_version, _plugin_version, @previous_contract_version, expected} =
             error.reason

    assert expected == apply(Alchemy.Plugin, :contract_version, [])
    assert error.plugins == [:old_version]
  end
end
