defmodule AlchemyMssp.RegistrationTest do
  use ExUnit.Case, async: true

  @manifest Module.concat([AlchemyMssp, Manifest])
  @handler Module.concat([AlchemyMssp, Handler])
  @start_time Module.concat([AlchemyMssp, StartTime])

  test "S1 manifest registers option 70 and core does not depend on the plugin" do
    manifest = apply(@manifest, :manifest, [])
    assert manifest.id == :mssp
    assert is_binary(manifest.version)
    assert manifest.contract_version == Alchemy.Plugin.contract_version()
    assert manifest.children == [@start_time]

    assert {:ok, snap} = AlchemyCore.PluginLoader.load([:alchemy_mssp])

    assert [registration] =
             Enum.filter(snap.registrations, &(&1.type == :protocol_handlers))

    assert registration.key == :mssp
    assert registration.owner == :mssp
    assert registration.module == @handler
    assert apply(registration.module, :options, []) == [70]

    assert %{id: :mssp, specs: [_spec]} = Enum.find(snap.children, &(&1.id == :mssp))
    refute MapSet.member?(app_graph(:alchemy_core), :alchemy_mssp)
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
