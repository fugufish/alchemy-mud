defmodule AlchemyAccounts.ManifestTest do
  use ExUnit.Case, async: false

  test "loads accounts with no registrations, children, or requirements" do
    assert {:ok, snapshot} = AlchemyCore.PluginLoader.load([:alchemy_accounts])
    assert snapshot.ids == [:accounts]
    assert snapshot.registrations == []
    assert snapshot.children == [%{id: :accounts, specs: []}]

    manifest = apply(Module.concat([AlchemyAccounts, Manifest]), :manifest, [])
    assert manifest.id == :accounts
    assert manifest.version == "0.1.0"
    assert manifest.contract_version == Alchemy.Plugin.contract_version()
    assert manifest.requires == []
    assert manifest.migrations == nil
    assert manifest.registrations == []
    assert manifest.children == []

    assert Application.spec(:alchemy_accounts, :mod) == []

    refute Enum.any?(Process.registered(), fn name ->
             name |> Atom.to_string() |> String.starts_with?("Elixir.AlchemyAccounts")
           end)
  end
end
