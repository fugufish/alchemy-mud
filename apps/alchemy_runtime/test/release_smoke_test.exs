defmodule AlchemyRuntime.ReleaseSmokeTest do
  # S4: a second, sequential daemon boot of the same release with
  # ALCHEMY_PLUGINS absent reports the committed [:alchemy_telnet] default.
  # S10, S11: a daemon boot with ALCHEMY_PLUGINS=alchemy_web serves
  # GET /health, accepts a raw TCP connection on MUD_PORT, and reports
  # plugins == [:alchemy_web] with a running {:plugin, :alchemy_web} child.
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
    plugin_child_ids:
      AlchemyCore.PluginSupervisor
      |> Supervisor.which_children()
      |> Enum.map(&elem(&1, 0)),
    runtime_children: length(Supervisor.which_children(AlchemyRuntime.Supervisor)),
    listener_alive: is_pid(listener) and Process.alive?(listener),
    repo_port: Alchemy.Repo.config()[:port],
    repo_database: Alchemy.Repo.config()[:database],
    select_one: Alchemy.Repo.query!("SELECT 1").rows
  }

  IO.puts("SMOKE:" <> Base.encode64(:erlang.term_to_binary(result)))
  """

  # Runs on the booted node; GETs /health via :httpc and prints the result
  # as an encoded term after its own marker.
  @health_expr """
  Application.ensure_all_started(:inets)

  web_bind = System.get_env("WEB_BIND") || "127.0.0.1"
  web_port = System.get_env("WEB_PORT")
  url = "http://" <> web_bind <> ":" <> web_port <> "/health"

  health =
    case :httpc.request(:get, {String.to_charlist(url), []}, [], []) do
      {:ok, {{_proto, status, _reason}, _headers, body}} ->
        %{health_status: status, health_body: IO.iodata_to_binary(body)}

      {:error, reason} ->
        %{health_status: nil, health_body: inspect(reason)}
    end

  IO.puts("HEALTH:" <> Base.encode64(:erlang.term_to_binary(health)))
  """

  setup_all do
    db_port = System.get_env("DB_PORT")
    mud_port = System.get_env("MUD_PORT")
    web_port = System.get_env("WEB_PORT")

    base_env = [
      {"MIX_ENV", "prod"},
      {"DB_PORT", db_port},
      {"MUD_PORT", mud_port},
      {"WEB_PORT", web_port},
      {"POSTGRES_USER", System.get_env("POSTGRES_USER", "postgres")},
      {"POSTGRES_PASSWORD", System.get_env("POSTGRES_PASSWORD", "postgres")},
      # Unset an inherited POSTGRES_DB so the release uses the default
      # alchemy_dev database that bin/setup provisions.
      {"POSTGRES_DB", nil},
      # The web plugin refuses to start without a 64-byte-or-longer secret.
      {"SECRET_KEY_BASE", Base.encode64(:crypto.strong_rand_bytes(48))},
      # Unique node name so concurrent worktrees do not collide.
      {"RELEASE_NODE", "alchemy_smoke_#{db_port || "none"}"}
    ]

    build =
      System.cmd("mix", ["release", "alchemy", "--overwrite"],
        cd: @root,
        env: base_env,
        stderr_to_stdout: true
      )

    %{
      base_env: base_env,
      db_port: db_port,
      mud_port: mud_port,
      web_port: web_port,
      build: build
    }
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

  defp boot_and_inspect(env) do
    deadline = System.monotonic_time(:millisecond) + @boot_timeout_ms

    assert :ok == poll(fn -> not match?({_, 0}, release(["pid"], env)) end, deadline),
           "a daemon already answers bin/alchemy pid before boot"

    {daemon_output, daemon_status} = release(["daemon"], env)
    assert daemon_status == 0, daemon_output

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

    encoded |> Base.decode64!() |> :erlang.binary_to_term()
  end

  defp run_health_check(env) do
    {rpc_output, rpc_status} = release(["rpc", @health_expr], env)
    assert rpc_status == 0, rpc_output
    assert [_, encoded] = Regex.run(~r/HEALTH:(\S+)/, rpc_output), rpc_output

    encoded |> Base.decode64!() |> :erlang.binary_to_term()
  end

  defp stop_and_wait(env) do
    release(["stop"], env)

    deadline = System.monotonic_time(:millisecond) + @boot_timeout_ms

    assert :ok == poll(fn -> not match?({_, 0}, release(["pid"], env)) end, deadline),
           "bin/alchemy pid still answers after stop"

    {"MUD_PORT", mud_port} = List.keyfind(env, "MUD_PORT", 0)
    mud_port = String.to_integer(mud_port)

    refused? = fn ->
      case :gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 500) do
        {:error, _} ->
          true

        {:ok, socket} ->
          :gen_tcp.close(socket)
          false
      end
    end

    assert :ok == poll(refused?, deadline), "MUD_PORT still accepts connections after stop"
  end

  test "S4: a second boot with ALCHEMY_PLUGINS unset reports the committed default", %{
    base_env: base_env,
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

    env = base_env ++ [{"ALCHEMY_PLUGINS", nil}]

    on_exit(fn -> stop_and_wait(env) end)

    result = boot_and_inspect(env)

    assert result.child_ids == @start_order
    assert result.plugins == [:alchemy_telnet]
    assert result.runtime_children == 0
    assert result.listener_alive

    stop_and_wait(env)
  end

  test "S10, S11: a boot with ALCHEMY_PLUGINS=alchemy_web serves /health and MUD_PORT", %{
    base_env: base_env,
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

    env = base_env ++ [{"ALCHEMY_PLUGINS", "alchemy_web"}]

    on_exit(fn -> stop_and_wait(env) end)

    result = boot_and_inspect(env)

    assert :alchemy_core in result.apps
    assert :alchemy_runtime in result.apps
    assert result.child_ids == @start_order
    assert result.plugins == [:alchemy_web]
    assert {:plugin, :alchemy_web} in result.plugin_child_ids
    assert result.plugin_children >= 1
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

    health = run_health_check(env)
    assert health.health_status == 200
    assert health.health_body == ~s({"status":"ok"})

    stop_and_wait(env)
  end
end
