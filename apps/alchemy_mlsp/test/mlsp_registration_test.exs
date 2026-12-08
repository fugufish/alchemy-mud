defmodule AlchemyMlsp.RegistrationTest do
  use ExUnit.Case, async: true
  @manifest Module.concat([AlchemyMlsp, Manifest])

  test "S1 empty manifest loads without runtime MTTS or Telnet dependencies" do
    assert Code.ensure_loaded?(@manifest)
    manifest = apply(@manifest, :manifest, [])
    assert %Alchemy.Plugin.Manifest{} = manifest
    assert manifest.id == :mlsp
    assert is_binary(manifest.version)
    assert manifest.contract_version == Alchemy.Plugin.contract_version()
    assert manifest.requires == []
    assert manifest.registrations == []
    assert manifest.children == []

    assert {:ok, %{ids: [:mlsp], registrations: [], children: [%{id: :mlsp, specs: []}]}} =
             AlchemyCore.PluginLoader.load([:alchemy_mlsp])

    refute MapSet.member?(app_graph(:alchemy_core), :alchemy_mlsp)
    refute MapSet.member?(app_graph(:alchemy_mlsp), :alchemy_mtts)
    refute MapSet.member?(app_graph(:alchemy_mlsp), :alchemy_telnet)

    for path <- Path.wildcard(Application.app_dir(:alchemy_mlsp, "ebin/*.beam")) do
      assert {:ok, {_, [imports: imports]}} =
               :beam_lib.chunks(String.to_charlist(path), [:imports])

      refute Enum.any?(imports, fn {module, _, _} ->
               String.starts_with?(Atom.to_string(module), "Elixir.AlchemyMtts")
             end)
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
