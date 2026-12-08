defmodule AlchemyRuntime.ReleaseMigrateTest do
  # S3: build alchemy_plugin_fixture and apply migrations with
  # bin/alchemy_plugin_fixture eval. No Mix, and no daemon.
  use ExUnit.Case, async: false

  @moduletag timeout: 300_000

  @root Path.expand("../../..", __DIR__)
  @bin Path.join(@root, "_build/prod/rel/alchemy_plugin_fixture/bin/alchemy_plugin_fixture")
  @database "alchemy_release_migrate"
  @core_baseline 20_261_204_000_000
  @plugin_notes 20_261_204_000_100

  @eval_expr """
  Application.load(:alchemy_runtime)
  Application.put_env(:alchemy_runtime, :plugins, [:alchemy_fixture_plugin])
  Alchemy.Release.migrate()

  result = %{
    sources: AlchemyCore.Migrator.sources(AlchemyCore.Migrator.configured_plugins()),
    migrations: Alchemy.Release.migrations()
  }

  IO.puts("MIGRATE:" <> Base.encode64(:erlang.term_to_binary(result)))
  """

  test "ships the plugin migrations and applies them with owners" do
    release = Module.concat(["Alchemy", "Release"])

    assert Code.ensure_loaded?(release),
           "expected #{inspect(release)} to be compiled and loadable"

    db_port = System.get_env("DB_PORT")
    assert db_port not in [nil, ""], "export DB_PORT before mix test"

    web_port = System.get_env("WEB_PORT")
    assert web_port not in [nil, ""], "export WEB_PORT before mix test"

    repo_config = Application.fetch_env!(:alchemy_core, Alchemy.Repo)
    refuse_remote!(repo_config)
    recreate_database!(repo_config, @database)

    env = [
      {"MIX_ENV", "prod"},
      {"DB_PORT", db_port},
      {"WEB_PORT", web_port},
      {"POSTGRES_USER", System.get_env("POSTGRES_USER", "postgres")},
      {"POSTGRES_PASSWORD", System.get_env("POSTGRES_PASSWORD", "postgres")},
      {"POSTGRES_DB", @database},
      {"DB_HOST", System.get_env("DB_HOST")},
      {"RELEASE_NODE", "alchemy_plugin_fixture_#{db_port}"}
    ]

    {build_output, build_status} =
      System.cmd("mix", ["release", "alchemy_plugin_fixture", "--overwrite"],
        cd: @root,
        env: env,
        stderr_to_stdout: true
      )

    assert build_status == 0, "mix release failed:\n#{build_output}"
    assert File.exists?(@bin)

    {eval_output, eval_status} =
      System.cmd(@bin, ["eval", @eval_expr], env: env, stderr_to_stdout: true)

    assert eval_status == 0, eval_output
    assert [_, encoded] = Regex.run(~r/MIGRATE:(\S+)/, eval_output), eval_output

    result = encoded |> Base.decode64!() |> :erlang.binary_to_term()
    assert {:ok, sources} = result.sources

    plugin_source = Enum.find(sources, &(&1.owner == :fixture_plugin))

    assert plugin_source,
           "expected a :fixture_plugin migration source, got: #{inspect(sources)}"

    assert plugin_source.path =~
             ~r{_build/prod/rel/alchemy_plugin_fixture/lib/alchemy_fixture_plugin-[^/]+/priv/repo/migrations\z}

    assert File.dir?(plugin_source.path)

    assert {:ok, migrations} = result.migrations

    assert Enum.any?(migrations, fn migration ->
             migration.version == @core_baseline and migration.owner == :alchemy_core and
               migration.status == :up
           end)

    assert Enum.any?(migrations, fn migration ->
             migration.version == @plugin_notes and migration.owner == :fixture_plugin and
               migration.status == :up
           end)
  end

  defp refuse_remote!(config) do
    hostname = Keyword.get(config, :hostname)
    socket_dir = Keyword.get(config, :socket_dir)

    local? =
      hostname in ["localhost", "127.0.0.1"] or
        (is_binary(socket_dir) and String.starts_with?(socket_dir, "/"))

    unless local? do
      raise "refusing non-local database host"
    end
  end

  defp recreate_database!(config, database) do
    opts =
      config
      |> Keyword.take([:hostname, :port, :socket_dir, :username, :password])
      |> Keyword.put(:database, "postgres")

    {:ok, conn} = Postgrex.start_link(opts)

    try do
      Postgrex.query!(conn, "DROP DATABASE IF EXISTS #{quote_ident(database)} WITH (FORCE)", [])
      Postgrex.query!(conn, "CREATE DATABASE #{quote_ident(database)}", [])
    after
      GenServer.stop(conn)
    end
  end

  defp quote_ident(name) do
    if not Regex.match?(~r/^[a-z_][a-z0-9_]*$/, name) do
      raise "refusing database name #{inspect(name)}"
    end

    ~s("#{name}")
  end
end
