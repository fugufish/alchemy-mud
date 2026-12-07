defmodule AlchemyTelnet.RegistrationTest do
  use ExUnit.Case, async: true
  @manifest Module.concat([AlchemyTelnet, Manifest])
  @handler Module.concat([AlchemyTelnet, Handler])

  test "S1 manifest and plugin loader expose exactly the baseline handler" do
    manifest = apply(@manifest, :manifest, [])
    assert manifest.id == :telnet
    assert manifest.version == "0.1.0"
    assert manifest.contract_version == Alchemy.Plugin.contract_version()
    assert {:ok, snapshot} = AlchemyCore.PluginLoader.load([:alchemy_telnet])
    assert [registration] = snapshot.registrations
    assert registration.type == :protocol_handlers
    assert registration.key == :telnet_baseline
    assert registration.owner == :telnet
    assert registration.module == @handler
    assert registration.contract_version == Alchemy.Plugin.contract_version()
    assert apply(registration.module, :options, []) == [0, 3, 6]
    refute MapSet.member?(app_graph(:alchemy_core), :alchemy_telnet)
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
