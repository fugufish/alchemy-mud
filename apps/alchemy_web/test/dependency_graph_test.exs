defmodule AlchemyWeb.DependencyGraphTest do
  # S10 (T54 contract): alchemy_web's compiled .app and Mix deps tree reach
  # only alchemy_core inside the umbrella, with Phoenix/Bandit/Jason allowed
  # in web's own dependency closure, but still never alchemy_runtime, cowboy,
  # or plug_cowboy. Supersedes T52's "web depends on nothing but
  # alchemy_core, including no phoenix" contract.
  use ExUnit.Case, async: true

  @forbidden [:alchemy_runtime, :cowboy, :plug_cowboy]
  @top_level [:alchemy_core, :phoenix, :bandit, :jason]
  @root Path.expand("../../..", __DIR__)

  defp manifest_module, do: Module.concat(["AlchemyWeb", "Manifest"])

  defp forbidden?(app), do: app in @forbidden

  defp app_file_deps(app) do
    path = Application.app_dir(app, "ebin/#{app}.app")

    case :file.consult(String.to_charlist(path)) do
      {:ok, [{:application, ^app, props}]} ->
        optional_applications = Keyword.get(props, :optional_applications, [])

        required =
          (Keyword.get(props, :applications, []) -- optional_applications) ++
            Keyword.get(props, :included_applications, [])

        optional = Enum.filter(optional_applications, &app_present?/1)

        required ++ optional

      _ ->
        []
    end
  rescue
    ArgumentError -> []
  end

  defp app_present?(app) do
    path = Application.app_dir(app, "ebin/#{app}.app")
    File.regular?(path)
  rescue
    ArgumentError -> false
  end

  defp app_graph(app, seen \\ MapSet.new()) do
    if MapSet.member?(seen, app) do
      seen
    else
      app
      |> app_file_deps()
      |> Enum.reduce(MapSet.put(seen, app), &app_graph/2)
    end
  end

  defp umbrella_apps do
    apps_dir = Path.join(@root, "apps")

    apps_dir
    |> File.ls!()
    |> Enum.filter(&File.regular?(Path.join([apps_dir, &1, "mix.exs"])))
    |> MapSet.new(&String.to_atom/1)
  end

  defp other_umbrella(apps) do
    apps
    |> MapSet.new()
    |> MapSet.intersection(umbrella_apps())
    |> MapSet.delete(:alchemy_web)
  end

  test "compiled alchemy_web.app has no mod and sets the plugin manifest" do
    assert Mix.Project.config()[:app] == :alchemy_web

    path = Application.app_dir(:alchemy_web, "ebin/alchemy_web.app")

    assert {:ok, [{:application, :alchemy_web, props}]} =
             :file.consult(String.to_charlist(path))

    refute Keyword.has_key?(props, :mod)

    got = Keyword.get(props, :env, [])[:plugin_manifest]

    assert got == manifest_module(),
           "plugin_manifest is #{inspect(got)}, expected #{inspect(manifest_module())}"
  end

  test "alchemy_web depends on alchemy_core, phoenix, bandit, and jason, never cowboy or alchemy_runtime" do
    assert Mix.Project.config()[:app] == :alchemy_web

    top_level =
      Mix.Dep.cached()
      |> Enum.filter(& &1.top_level)
      |> Enum.map(& &1.app)
      |> Enum.sort()

    assert top_level == Enum.sort(@top_level),
           "expected the top-level dependencies to be #{inspect(Enum.sort(@top_level))}, got #{inspect(top_level)}"

    app_closure = :alchemy_web |> app_graph() |> MapSet.delete(:alchemy_web)

    deps =
      Mix.Project.deps_tree()
      |> Enum.flat_map(fn {app, children} -> [app | children] end)
      |> Enum.uniq()

    assert Enum.filter(app_closure, &forbidden?/1) == []
    assert Enum.filter(deps, &forbidden?/1) == []
    assert other_umbrella(app_closure) == MapSet.new([:alchemy_core])
    assert other_umbrella(deps) == MapSet.new([:alchemy_core])
  end

  test "mix.lock never pulls in cowboy or plug_cowboy" do
    lock_path = Path.join(@root, "mix.lock")
    content = File.read!(lock_path)

    refute content =~ "\"cowboy\":", "cowboy must not appear in mix.lock"
    refute content =~ "\"plug_cowboy\":", "plug_cowboy must not appear in mix.lock"
  end
end
