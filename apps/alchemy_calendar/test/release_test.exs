defmodule AlchemyCalendar.ReleaseTest do
  use ExUnit.Case, async: false

  @moduletag timeout: 300_000
  @root Path.expand("../../..", __DIR__)
  @bin Path.join(@root, "_build/prod/rel/alchemy/bin/alchemy")
  @database "alchemy_calendar_release"
  @core_baseline 20_261_204_000_000
  @calendar_version 20_261_207_004_600
  @world_clock_version 20_261_209_004_800

  @eval_expr """
  Application.load(:alchemy_runtime)
  Application.put_env(:alchemy_runtime, :plugins, [:alchemy_calendar])
  Alchemy.Release.migrate()
  plugins = AlchemyCore.Migrator.configured_plugins()

  result = %{
    loader: AlchemyCore.PluginLoader.load(plugins),
    sources: AlchemyCore.Migrator.sources(plugins),
    migrations: Alchemy.Release.migrations(),
    mod: Application.spec(:alchemy_calendar, :mod),
    repo: Process.whereis(Alchemy.Repo),
    calendar_processes: Enum.filter(Process.registered(), fn name ->
      name |> Atom.to_string() |> String.starts_with?("Elixir.AlchemyCalendar")
    end)
  }

  IO.puts("CALENDAR:" <> Base.encode64(:erlang.term_to_binary(result)))
  """

  test "release ships and migrates calendar and world clocks with no calendar processes" do
    release = Module.concat(["Alchemy", "Release"])
    assert Code.ensure_loaded?(release)

    db_port = System.fetch_env!("DB_PORT")
    config = Application.fetch_env!(:alchemy_core, Alchemy.Repo)
    refuse_remote!(config)
    recreate_database!(config, @database)

    env = [
      {"MIX_ENV", "prod"},
      {"DB_PORT", db_port},
      {"POSTGRES_USER", System.get_env("POSTGRES_USER", "postgres")},
      {"POSTGRES_PASSWORD", System.get_env("POSTGRES_PASSWORD", "postgres")},
      {"POSTGRES_DB", @database},
      {"DB_HOST", System.get_env("DB_HOST")},
      {"RELEASE_NODE", "alchemy_calendar_release_#{db_port}"}
    ]

    {build_output, build_status} =
      System.cmd("mix", ["release", "alchemy", "--overwrite"],
        cd: @root,
        env: env,
        stderr_to_stdout: true
      )

    assert build_status == 0, "mix release failed:\n#{build_output}"
    assert File.exists?(@bin)

    {eval_output, eval_status} =
      System.cmd(@bin, ["eval", @eval_expr], env: env, stderr_to_stdout: true)

    assert eval_status == 0, eval_output
    assert [_, encoded] = Regex.run(~r/CALENDAR:(\S+)/, eval_output), eval_output
    result = encoded |> Base.decode64!() |> :erlang.binary_to_term()

    clock_supervisor = Module.concat(["AlchemyCalendar", "WorldClock", "Supervisor"])

    assert {:ok, snapshot} = result.loader
    assert :calendar in snapshot.ids
    assert %{id: :calendar, specs: [spec]} = Enum.find(snapshot.children, &(&1.id == :calendar))
    assert %{start: {^clock_supervisor, :start_link, [_opts]}, type: :supervisor} = spec
    refute Enum.any?(snapshot.registrations, &(&1.owner == :calendar))

    assert {:ok, sources} = result.sources
    calendar_source = Enum.find(sources, &(&1.owner == :calendar))
    assert calendar_source

    assert calendar_source.path =~
             ~r{_build/prod/rel/alchemy/lib/alchemy_calendar-[^/]+/priv/repo/migrations\z}

    assert File.dir?(calendar_source.path)

    assert {:ok, migrations} = result.migrations

    assert Enum.any?(
             migrations,
             &(&1.version == @core_baseline and &1.owner == :alchemy_core and &1.status == :up)
           )

    assert Enum.any?(
             migrations,
             &(&1.version == @calendar_version and &1.owner == :calendar and &1.status == :up)
           )

    assert Enum.any?(
             migrations,
             &(&1.version == @world_clock_version and &1.owner == :calendar and &1.status == :up)
           )

    assert result.mod == []
    assert result.repo == nil
    assert result.calendar_processes == []

    opts =
      config
      |> Keyword.take([:hostname, :port, :socket_dir, :username, :password])
      |> Keyword.put(:database, @database)

    {:ok, conn} = Postgrex.start_link(opts)

    try do
      assert %{rows: [[table]]} =
               Postgrex.query!(conn, "SELECT to_regclass('calendar_revisions')::text", [])

      assert table == "calendar_revisions"

      assert %{rows: [[clocks]]} =
               Postgrex.query!(conn, "SELECT to_regclass('world_clocks')::text", [])

      assert clocks == "world_clocks"
    after
      GenServer.stop(conn)
    end
  end

  defp refuse_remote!(config) do
    hostname = Keyword.get(config, :hostname)
    socket_dir = Keyword.get(config, :socket_dir)

    unless hostname in ["localhost", "127.0.0.1"] or
             (is_binary(socket_dir) and String.starts_with?(socket_dir, "/")) do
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
    unless Regex.match?(~r/^[a-z_][a-z0-9_]*$/, name),
      do: raise("refusing database name #{inspect(name)}")

    ~s("#{name}")
  end
end
