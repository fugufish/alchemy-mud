defmodule AlchemyEcho.RegistrationTest do
  use ExUnit.Case, async: true

  @manifest Module.concat([AlchemyEcho, Manifest])
  @handler Module.concat([AlchemyEcho, Handler])

  test "S1 manifest and plugin loader expose exactly the ECHO handler" do
    manifest = apply(@manifest, :manifest, [])
    assert manifest.id == :echo
    assert manifest.version == "0.1.0"
    assert manifest.contract_version == Alchemy.Plugin.contract_version()
    assert [registration] = manifest.registrations
    assert registration.type == :protocol_handlers
    assert registration.key == :echo
    assert registration.owner == :echo
    assert registration.module == @handler
    assert registration.contract_version == Alchemy.Plugin.contract_version()
    assert registration.metadata == []

    assert {:ok, snapshot} = AlchemyCore.PluginLoader.load([:alchemy_echo])
    assert [loaded] = Enum.filter(snapshot.registrations, &(&1.type == :protocol_handlers))
    assert loaded.type == :protocol_handlers
    assert loaded.key == :echo
    assert loaded.owner == :echo
    assert loaded.module == @handler
    assert loaded.contract_version == Alchemy.Plugin.contract_version()
    assert apply(loaded.module, :options, []) == [1]

    refute MapSet.member?(app_graph(:alchemy_core), :alchemy_echo)
    refute MapSet.member?(app_graph(:alchemy_telnet), :alchemy_echo)
    assert MapSet.member?(app_graph(:alchemy_echo), :alchemy_core)
    assert MapSet.member?(app_graph(:alchemy_echo), :alchemy_telnet)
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
