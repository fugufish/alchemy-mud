defmodule AlchemyCore.TestPluginStartup do
  @moduledoc false

  alias AlchemyCore.TestFixtures

  @root Path.expand("../../../..", __DIR__)
  @web Path.join(@root, "apps/alchemy_web")
  @build_lib Path.join(@root, "_build/test/lib")

  @web_env_apps [
    :alchemy_core,
    :alchemy_runtime,
    :alchemy_web,
    :logger,
    :ecto,
    :ecto_sql,
    :postgrex,
    :db_connection,
    :phoenix,
    :phoenix_pubsub,
    :bandit,
    :plug
  ]

  @doc """
  Boots the real, compiled `:alchemy_web` plugin in an isolated `:peer` node
  (used by S3/S4/S5/S6/S7/S8). Unlike `with_peer/3-4`, which loads only
  synthetic `TestFixtures` application specs, this loads the real compiled
  `.app` for `:alchemy_web` and its whole dependency closure's ebin paths.

  `opts`:
    * `:plugins` - the peer's `:alchemy_runtime, :plugins` list (default `[:alchemy_web]`).
    * `:env_overrides` - `{app, key, value}` tuples deep-merged into the peer's env
      after the base copy, applied in order (used by S7's busy-port override).
    * `:omit_keys` - `{app, key}` tuples removed from the copied env before it is
      pushed to the peer (used by S6 to omit `SECRET_KEY_BASE`-derived config).

  `callback.(peer, result)` runs with the peer still alive; the peer, its
  prepended ebin paths, and any env mutation are always cleaned up.
  """
  def with_web_peer(opts \\ [], callback) when is_function(callback, 2) do
    ensure_web_compiled!()
    ebin_paths = web_ebin_closure()
    Enum.each(ebin_paths, &Code.prepend_path/1)

    paths = :code.get_path()
    {:ok, peer, _node} = :peer.start_link(%{connection: :standard_io, args: [~c"-pa" | paths]})

    try do
      :ok = :peer.call(peer, Application, :load, [:alchemy_core])
      :ok = :peer.call(peer, Application, :load, [:alchemy_web])

      omit_keys = Keyword.get(opts, :omit_keys, [])

      env =
        Enum.map(@web_env_apps, fn app ->
          all = Application.get_all_env(app)

          all =
            Enum.reduce(omit_keys, all, fn {omit_app, key}, acc ->
              if omit_app == app, do: Keyword.delete(acc, key), else: acc
            end)

          {app, all}
        end)

      :ok = :peer.call(peer, Application, :put_all_env, [env])
      :ok = :peer.call(peer, Logger, :configure, [[level: :warning]])

      :ok =
        :peer.call(peer, Application, :put_env, [
          :alchemy_runtime,
          :plugins,
          Keyword.get(opts, :plugins, [:alchemy_web])
        ])

      Enum.each(Keyword.get(opts, :env_overrides, []), fn {app, key, value} ->
        existing = :peer.call(peer, Application, :get_env, [app, key])
        merged = deep_merge(existing, value)
        :ok = :peer.call(peer, Application, :put_env, [app, key, merged])
      end)

      result = :peer.call(peer, Application, :ensure_all_started, [:alchemy_core], 30_000)
      callback.(peer, result)
    after
      :peer.stop(peer)
      Enum.each(ebin_paths, &Code.delete_path/1)
    end
  end

  @doc """
  S8: resolves the named `AlchemyWeb.Supervisor` process under
  `AlchemyCore.PluginSupervisor`'s `:alchemy_web` subtree, re-resolving after
  each kill, kills it `times` times, then reports whether the plugin subtree
  shut down, whether the outer plugin supervisor dropped it, and whether
  `AlchemyCore.TcpListener` is still alive and accepting connections. Runs
  inside the peer via `:peer.call/4`.
  """
  def observe_web_supervisor_crash(times \\ 4) do
    plugin_supervisor = Process.whereis(AlchemyCore.PluginSupervisor)
    listener = Process.whereis(AlchemyCore.TcpListener)
    web_supervisor = Module.concat(["AlchemyWeb", "Supervisor"])

    [{_, subtree, :supervisor, _}] =
      plugin_supervisor
      |> Supervisor.which_children()
      |> Enum.filter(fn {id, _pid, _type, _mods} -> id == :alchemy_web end)

    ref = Process.monitor(subtree)

    for _ <- 1..times do
      pid = Process.whereis(web_supervisor)
      true = is_pid(pid)
      Process.exit(pid, :kill)
    end

    down =
      receive do
        {:DOWN, ^ref, :process, ^subtree, reason} -> {:down, reason}
      after
        10_000 -> :timeout
      end

    %{
      down: down,
      children: Supervisor.which_children(plugin_supervisor),
      listener_alive: is_pid(listener) and Process.alive?(listener),
      tcp_connect: tcp_connect?(listener)
    }
  end

  defp tcp_connect?(listener) when is_pid(listener) do
    port = apply(AlchemyCore.TcpListener, :port, [])

    case :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false], 1_000) do
      {:ok, socket} ->
        :gen_tcp.close(socket)
        true

      _ ->
        false
    end
  end

  defp tcp_connect?(_listener), do: false

  @doc """
  S5: starts a process-global trace of `AlchemyCore.EventBus.dispatch/2`
  calls, collected by a dedicated, registered tracer process so messages
  survive the short-lived `:peer.call/4` RPC process that starts the trace.
  """
  def start_dispatch_trace do
    unless Process.whereis(:health_dispatch_trace_collector) do
      collector = spawn(fn -> dispatch_trace_loop([]) end)
      Process.register(collector, :health_dispatch_trace_collector)
    end

    :erlang.trace_pattern({AlchemyCore.EventBus, :dispatch, 2}, [], [:local])

    :erlang.trace(:all, true, [
      :call,
      {:tracer, Process.whereis(:health_dispatch_trace_collector)}
    ])

    :ok
  end

  @doc "S5: stops the trace started by `start_dispatch_trace/0` and returns `{pid, args}` calls seen."
  def collect_dispatch_trace do
    :erlang.trace(:all, false, [:call])
    send(:health_dispatch_trace_collector, {:collect, self()})

    receive do
      {:dispatches, dispatches} -> dispatches
    after
      1_000 -> []
    end
  end

  defp dispatch_trace_loop(acc) do
    receive do
      {:trace, pid, :call, {AlchemyCore.EventBus, :dispatch, args}} ->
        dispatch_trace_loop([{pid, args} | acc])

      {:collect, from} ->
        send(from, {:dispatches, Enum.reverse(acc)})
        dispatch_trace_loop([])
    end
  end

  defp ensure_web_compiled! do
    {output, status} =
      System.cmd("mix", ["compile", "--no-deps-check"],
        cd: @web,
        env: [{"MIX_ENV", "test"}],
        stderr_to_stdout: true
      )

    unless status == 0, do: raise("mix compile of alchemy_web failed:\n#{output}")
    :ok
  end

  defp web_ebin_closure do
    :alchemy_web
    |> expand_app_closure(MapSet.new())
    |> MapSet.to_list()
    |> Enum.map(&Path.join(@build_lib, "#{&1}/ebin"))
    |> Enum.filter(&File.dir?/1)
  end

  defp expand_app_closure(app, seen) do
    if MapSet.member?(seen, app) do
      seen
    else
      seen = MapSet.put(seen, app)
      Enum.reduce(app_file_deps(app), seen, &expand_app_closure/2)
    end
  end

  defp app_file_deps(app) do
    path = Path.join([@build_lib, "#{app}", "ebin", "#{app}.app"])

    case :file.consult(String.to_charlist(path)) do
      {:ok, [{:application, ^app, props}]} ->
        Keyword.get(props, :applications, []) ++ Keyword.get(props, :included_applications, [])

      _ ->
        []
    end
  end

  def with_peer(configured, callback), do: with_peer(configured, configured, callback)

  def with_peer(configured, loaded, callback) do
    with_peer(configured, loaded, [], callback)
  end

  def with_peer(configured, loaded, overrides, callback) when is_function(callback, 3) do
    paths = :code.get_path()
    {:ok, peer, _node} = :peer.start_link(%{connection: :standard_io, args: [~c"-pa" | paths]})

    try do
      :ok = :peer.call(peer, Application, :load, [:alchemy_core])

      env =
        [:alchemy_core, :alchemy_runtime, :logger, :ecto, :ecto_sql, :postgrex, :db_connection]
        |> Enum.map(fn app -> {app, Application.get_all_env(app)} end)

      :ok = :peer.call(peer, Application, :put_all_env, [env])

      Enum.each(overrides, fn {app, key, value} ->
        existing = :peer.call(peer, Application, :get_env, [app, key])
        merged = deep_merge(existing, value)
        :ok = :peer.call(peer, Application, :put_env, [app, key, merged])
      end)

      :ok = :peer.call(peer, Logger, :configure, [[level: :warning]])

      Enum.each(loaded, fn name ->
        :ok = :peer.call(peer, :application, :load, [TestFixtures.spec(name)])
        {:module, _} = :peer.call(peer, :code, :ensure_loaded, [TestFixtures.module(name)])
      end)

      :ok =
        :peer.call(peer, Application, :put_env, [
          :alchemy_runtime,
          :plugins,
          Enum.map(configured, &TestFixtures.app/1)
        ])

      result = :peer.call(peer, Application, :ensure_all_started, [:alchemy_core], 30_000)
      listener = :peer.call(peer, Process, :whereis, [AlchemyCore.TcpListener])
      callback.(peer, result, listener)
    after
      :peer.stop(peer)
    end
  end

  def listener_port do
    apply(AlchemyCore.TcpListener, :port, [])
  end

  defp deep_merge(old, new) when is_list(old) and is_list(new) do
    if Keyword.keyword?(old) and Keyword.keyword?(new) do
      Keyword.merge(old, new, fn _, left, right -> deep_merge(left, right) end)
    else
      new
    end
  end

  defp deep_merge(_, new), do: new

  def observe_crash do
    plugin_supervisor = Process.whereis(AlchemyCore.PluginSupervisor)
    core_supervisor = Process.whereis(AlchemyCore.Supervisor)
    listener = Process.whereis(AlchemyCore.TcpListener)

    [{_, subtree, :supervisor, _}] = Supervisor.which_children(plugin_supervisor)
    [{_, worker, _, _}] = Supervisor.which_children(subtree)
    ref = Process.monitor(subtree)
    Application.put_env(:alchemy_core, :crash_fixture, true)
    send(worker, :crash)

    down =
      receive do
        {:DOWN, ^ref, :process, ^subtree, reason} -> {:down, reason}
      after
        10_000 -> :timeout
      end

    %{
      down: down,
      children: Supervisor.which_children(plugin_supervisor),
      plugin_supervisor: {plugin_supervisor, Process.whereis(AlchemyCore.PluginSupervisor)},
      core_supervisor: {core_supervisor, Process.whereis(AlchemyCore.Supervisor)},
      listener: {listener, Process.whereis(AlchemyCore.TcpListener)},
      alive?: Enum.all?([plugin_supervisor, core_supervisor, listener], &Process.alive?/1)
    }
  end
end
