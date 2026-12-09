defmodule AlchemyAccounts.DependencyGraphTest do
  # S5: accounts never reaches the web stack, telnet, ECHO, or the runtime app.
  use ExUnit.Case, async: true

  @forbidden [
    :phoenix,
    :phoenix_pubsub,
    :phoenix_template,
    :plug,
    :bandit,
    :websock_adapter,
    :alchemy_web,
    :alchemy_telnet,
    :alchemy_echo,
    :alchemy_runtime
  ]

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

  defp app_graph(app, seen \\ MapSet.new()) do
    if MapSet.member?(seen, app) do
      seen
    else
      app
      |> app_file_deps()
      |> Enum.reduce(MapSet.put(seen, app), &app_graph/2)
    end
  end

  test "compiled alchemy_accounts.app has no forbidden applications" do
    path = Application.app_dir(:alchemy_accounts, "ebin/alchemy_accounts.app")

    assert {:ok, [{:application, :alchemy_accounts, props}]} =
             :file.consult(String.to_charlist(path))

    assert is_list(props[:applications])

    reachable = :alchemy_accounts |> app_graph() |> MapSet.delete(:alchemy_accounts)
    assert Enum.filter(reachable, &(&1 in @forbidden)) == []
  end

  test "alchemy_accounts Mix deps have no forbidden dependencies" do
    assert Mix.Project.config()[:app] == :alchemy_accounts

    deps =
      Mix.Project.deps_tree()
      |> Enum.flat_map(fn {app, children} -> [app | children] end)
      |> Enum.uniq()

    assert Enum.filter(deps, &(&1 in @forbidden)) == []
  end
end
