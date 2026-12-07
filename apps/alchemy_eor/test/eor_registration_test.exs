defmodule AlchemyEor.RegistrationTest do
  use ExUnit.Case, async: true
  @manifest Module.concat([AlchemyEor, Manifest])
  @handler Module.concat([AlchemyEor, Handler])

  test "S1 plugin loader registers only EOR and core has no EOR dependency" do
    _ = AlchemyTelnet.QMethod.new()
    manifest = apply(@manifest, :manifest, [])
    assert manifest.id == :eor
    assert manifest.version == "0.1.0"
    assert manifest.contract_version == Alchemy.Plugin.contract_version()
    assert {:ok, snapshot} = AlchemyCore.PluginLoader.load([:alchemy_eor])
    assert [registration] = snapshot.registrations
    assert registration.type == :protocol_handlers
    assert registration.key == :eor
    assert registration.owner == :eor
    assert registration.module == @handler
    assert registration.contract_version == Alchemy.Plugin.contract_version()
    assert apply(@handler, :options, []) == [25]
    refute MapSet.member?(app_graph(:alchemy_core), :alchemy_eor)
  end

  defp app_graph(app, seen \\ MapSet.new()) do
    if MapSet.member?(seen, app) do
      seen
    else
      Enum.reduce(app_file_deps(app), MapSet.put(seen, app), &app_graph/2)
    end
  end

  defp app_file_deps(app) do
    path = Application.app_dir(app, "ebin/#{app}.app")

    case :file.consult(String.to_charlist(path)) do
      {:ok, [{:application, ^app, props}]} ->
        Keyword.get(props, :applications, []) ++
          Keyword.get(props, :included_applications, []) ++
          Keyword.get(props, :optional_applications, [])

      _ ->
        []
    end
  rescue
    ArgumentError -> []
  end
end
