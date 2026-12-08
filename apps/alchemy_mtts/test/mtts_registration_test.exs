defmodule AlchemyMtts.RegistrationTest do
  use ExUnit.Case, async: true
  @manifest Module.concat([AlchemyMtts, Manifest])
  @handler Module.concat([AlchemyMtts, Handler])

  test "S1 manifest and plugin loader expose exactly the MTTS handler" do
    AlchemyMtts.Wire.assert_loaded!(@manifest)
    manifest = apply(@manifest, :manifest, [])
    assert manifest.id == :mtts
    assert is_binary(manifest.version)
    assert manifest.contract_version == Alchemy.Plugin.contract_version()
    assert manifest.requires == []

    assert {:ok, snapshot} = AlchemyCore.PluginLoader.load([:alchemy_mtts])
    assert snapshot.ids == [:mtts]
    assert [registration] = snapshot.registrations
    assert registration.type == :protocol_handlers
    assert registration.key == :mtts
    assert registration.owner == :mtts
    assert registration.module == @handler
    assert apply(registration.module, :options, []) == [24]
    refute MapSet.member?(app_graph(:alchemy_core), :alchemy_mtts)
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
