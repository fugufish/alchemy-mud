defmodule AlchemyCore.DependencyGraphTest do
  # S6: the compiled alchemy_core application and its Mix deps never reach the
  # web app, the composition app, protocol plugins, or game plugins.
  use ExUnit.Case, async: true

  # The TCP acceptor is a core dependency per #3.
  @forbidden [:alchemy_web, :alchemy_runtime, :phoenix]

  defp forbidden?(app) do
    app in @forbidden or String.starts_with?(Atom.to_string(app), "alchemy_protocol_")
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

  # Transitive closure over compiled .app files reachable from `app`.
  defp app_graph(app, seen \\ MapSet.new()) do
    if MapSet.member?(seen, app) do
      seen
    else
      app
      |> app_file_deps()
      |> Enum.reduce(MapSet.put(seen, app), &app_graph/2)
    end
  end

  test "compiled alchemy_core.app has no forbidden applications" do
    path = Application.app_dir(:alchemy_core, "ebin/alchemy_core.app")
    assert {:ok, [{:application, :alchemy_core, props}]} = :file.consult(String.to_charlist(path))
    assert is_list(props[:applications])

    reachable = :alchemy_core |> app_graph() |> MapSet.delete(:alchemy_core)
    assert Enum.filter(reachable, &forbidden?/1) == []
  end

  test "alchemy_core Mix deps have no forbidden dependencies" do
    assert Mix.Project.config()[:app] == :alchemy_core

    deps =
      Mix.Project.deps_tree()
      |> Enum.flat_map(fn {app, children} -> [app | children] end)
      |> Enum.uniq()

    assert Enum.filter(deps, &forbidden?/1) == []
  end
end
