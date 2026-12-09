defmodule AlchemyRuntime.ReleaseSmokeTest do
  # S2 and S3 against a real release: build `alchemy`, boot it as a daemon with
  # the default plugin list, and inspect the running node over rpc.
  use ExUnit.Case, async: false

  @moduletag timeout: 300_000

  @root Path.expand("../../..", __DIR__)
  @bin Path.join(@root, "_build/prod/rel/alchemy/bin/alchemy")
  @boot_timeout_ms 90_000
  @poll_ms 500

  @start_order [
    AlchemyCore.Config,
    AlchemyCore.Registries,
    Alchemy.Repo,
    AlchemyCore.Notifier,
    AlchemyCore.EventBus,
    AlchemyCore.TickScheduler,
    AlchemyCore.TickScheduler.DispatchSupervisor,
    AlchemyCore.EntitySupervisor,
    AlchemyCore.PluginSupervisor,
    AlchemyCore.Entity.BootLoader,
    AlchemyCore.ConnectionSupervisor,
    AlchemyCore.TcpListener
  ]

  # Runs on the booted node; prints the result as an encoded term after a marker.
  @inspect_expr """
  listener = Process.whereis(AlchemyCore.TcpListener)

  result = %{
    apps: Enum.map(Application.started_applications(), &elem(&1, 0)),
    child_ids:
      AlchemyCore.Supervisor
      |> Supervisor.which_children()
      |> Enum.map(&elem(&1, 0))
      |> Enum.reverse(),
    plugins: AlchemyRuntime.plugins(),
    plugin_children: length(Supervisor.which_children(AlchemyCore.PluginSupervisor)),
    runtime_children: length(Supervisor.which_children(AlchemyRuntime.Supervisor)),
    listener_alive: is_pid(listener) and Process.alive?(listener),
    repo_port: Alchemy.Repo.config()[:port],
    repo_database: Alchemy.Repo.config()[:database],
    select_one: Alchemy.Repo.query!("SELECT 1").rows
  }

  IO.puts("SMOKE:" <> Base.encode64(:erlang.term_to_binary(result)))
  """

  setup_all do
    db_port = System.get_env("DB_PORT")
    mud_port = System.get_env("MUD_PORT")
    web_port = System.get_env("WEB_PORT")

    env = [
      {"MIX_ENV", "prod"},
      {"DB_PORT", db_port},
      {"MUD_PORT", mud_port},
      {"WEB_PORT", web_port},
      {"POSTGRES_USER", System.get_env("POSTGRES_USER", "postgres")},
      {"POSTGRES_PASSWORD", System.get_env("POSTGRES_PASSWORD", "postgres")},
      # Unset an inherited POSTGRES_DB so the release uses the default
      # alchemy_dev database that bin/setup provisions.
      {"POSTGRES_DB", nil},
      # Unique node name so concurrent worktrees do not collide.
      {"RELEASE_NODE", "alchemy_smoke_#{db_port || "none"}"}
    ]

    build =
      System.cmd("mix", ["release", "alchemy", "--overwrite"],
        cd: @root,
        env: env,
        stderr_to_stdout: true
      )

    %{env: env, db_port: db_port, mud_port: mud_port, web_port: web_port, build: build}
  end

  defp release(args, env) do
    if File.exists?(@bin) do
      System.cmd(@bin, args, env: env, stderr_to_stdout: true)
    else
      {"missing #{@bin}", :missing}
    end
  end

  defp poll(fun, deadline) do
    cond do
      fun.() ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        :timeout

      true ->
        Process.sleep(@poll_ms)
        poll(fun, deadline)
    end
  end

  test "release boots core and runtime with the default plugin list", %{
    env: env,
    db_port: db_port,
    mud_port: mud_port,
    web_port: web_port,
    build: {build_output, build_status}
  } do
    assert db_port not in [nil, ""], "export DB_PORT before mix test"
    assert mud_port not in [nil, ""], "export MUD_PORT before mix test"
    assert web_port not in [nil, ""], "export WEB_PORT before mix test"
    assert build_status == 0, "mix release failed:\n#{build_output}"
    assert File.exists?(@bin)

    on_exit(fn -> release(["stop"], env) end)

    {daemon_output, daemon_status} = release(["daemon"], env)
    assert daemon_status == 0, daemon_output

    deadline = System.monotonic_time(:millisecond) + @boot_timeout_ms

    assert :ok == poll(fn -> match?({_, 0}, release(["pid"], env)) end, deadline),
           "bin/alchemy pid did not succeed within #{@boot_timeout_ms}ms"

    started? = fn ->
      case release(["rpc", "IO.puts(Process.whereis(AlchemyRuntime.Supervisor) != nil)"], env) do
        {out, 0} -> String.contains?(out, "true")
        _ -> false
      end
    end

    assert :ok == poll(started?, deadline), "alchemy_runtime did not start in time"

    {rpc_output, rpc_status} = release(["rpc", @inspect_expr], env)
    assert rpc_status == 0, rpc_output
    assert [_, encoded] = Regex.run(~r/SMOKE:(\S+)/, rpc_output), rpc_output

    result = encoded |> Base.decode64!() |> :erlang.binary_to_term()

    assert :alchemy_core in result.apps
    assert :alchemy_runtime in result.apps
    assert result.child_ids == @start_order
    assert result.plugins == [:alchemy_telnet]
    assert result.plugin_children == 0
    assert result.runtime_children == 0
    assert result.listener_alive

    assert {:ok, socket} =
             :gen_tcp.connect(
               ~c"127.0.0.1",
               String.to_integer(mud_port),
               [:binary, active: false],
               1_000
             )

    :ok = :gen_tcp.close(socket)
    assert result.repo_port == String.to_integer(db_port)
    assert result.repo_database == "alchemy_dev"
    assert result.select_one == [[1]]
  end
end
