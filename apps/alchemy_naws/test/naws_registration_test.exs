defmodule AlchemyNaws.RegistrationTest do
  use ExUnit.Case, async: true
  @manifest Module.concat([AlchemyNaws, Manifest])
  @handler Module.concat([AlchemyNaws, Handler])

  test "S1 manifest and loader register only NAWS" do
    assert %{id: :naws, version: "0.1.0", requires: [], contract_version: version} =
             apply(@manifest, :manifest, [])

    assert version == Alchemy.Plugin.contract_version()

    assert {:ok, %{ids: [:naws], registrations: [registration]}} =
             AlchemyCore.PluginLoader.load([:alchemy_naws])

    assert %{type: :protocol_handlers, key: :naws, owner: :naws, module: @handler} =
             registration

    assert registration.contract_version == version
    assert registration.metadata == []
    assert apply(@handler, :options, []) == [31]

    for app <- [:alchemy_core, :alchemy_telnet] do
      refute MapSet.member?(app_graph(app), :alchemy_naws)
    end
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
