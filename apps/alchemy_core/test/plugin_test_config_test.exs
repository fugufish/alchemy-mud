defmodule AlchemyCore.PluginTestConfigTest do
  # T57 S3: MIX_ENV=test boots core without resolving or requiring alchemy_telnet.
  use ExUnit.Case, async: false

  @root Path.expand("../../..", __DIR__)

  test "test config keeps core plugin list independent of alchemy_telnet" do
    config_exs = File.read!(Path.join(@root, "config/config.exs"))
    assert config_exs =~ "config :alchemy_runtime, :plugins, [:alchemy_telnet]"
    assert config_exs =~ "protocol_handlers: [:telnet_baseline]"
    assert config_exs =~ "%{module: AlchemyTelnet.Handler, offer: [{:will, 3}, {:will, 0}]}"

    test_exs_path = Path.join(@root, "config/test.exs")
    assert File.exists?(test_exs_path), "expected #{test_exs_path} to exist"
    test_exs = File.read!(test_exs_path)
    assert test_exs =~ "config :alchemy_runtime, :plugins, []"
    assert test_exs =~ "protocol_handlers: []"
    assert test_exs =~ "handlers: []"

    plugins = Application.fetch_env!(:alchemy_runtime, :plugins)
    refute :alchemy_telnet in plugins

    connection =
      :alchemy_core
      |> Application.fetch_env!(AlchemyCore.TcpListener)
      |> Keyword.fetch!(:connection)

    refute :telnet_baseline in Keyword.get(connection, :protocol_handlers, [])
    refute Enum.any?(Keyword.get(connection, :handlers, []), &telnet_handler?/1)

    assert is_pid(Process.whereis(AlchemyCore.Supervisor))

    assert {:ok, snapshot} = AlchemyCore.PluginLoader.load(plugins)
    refute :telnet in snapshot.ids

    refute MapSet.member?(app_graph(:alchemy_core), :alchemy_telnet)
  end

  defp telnet_handler?(%{module: AlchemyTelnet.Handler}), do: true
  defp telnet_handler?({AlchemyTelnet.Handler, _opts}), do: true
  defp telnet_handler?(AlchemyTelnet.Handler), do: true
  defp telnet_handler?(_), do: false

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
