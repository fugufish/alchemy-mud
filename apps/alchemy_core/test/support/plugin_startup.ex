defmodule AlchemyCore.TestPluginStartup do
  @moduledoc false

  alias AlchemyCore.TestFixtures

  @root Path.expand("../../../..", __DIR__)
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
    * `:omit_nested_keys` - `{app, key, nested_key}` tuples: `nested_key` is deleted
      from the *keyword value* stored at `key`, leaving the rest of that keyword
      (e.g. `:http`/`:adapter`/`:server`) intact (used by S6 to omit only
      `:secret_key_base` from the endpoint's config, not the whole endpoint config).
    * `:unset_env_vars` - OS environment variable names deleted from this process's
      env before the peer is spawned (and restored in `after`), since `:peer`
      inherits the parent's OS environment at spawn (used by S6 to boot with
      `SECRET_KEY_BASE` genuinely absent, not just absent from app env).

  `callback.(peer, result)` runs with the peer still alive; the peer and any
  OS env mutation are always cleaned up. The parent VM's code path and
  `Alchemy_web`'s compiled artifacts are never mutated here.
  """
  def with_web_peer(opts \\ [], callback) when is_function(callback, 2) do
    ensure_web_compiled_once!()

    unset_env_vars = Keyword.get(opts, :unset_env_vars, [])
    saved_env_vars = Enum.map(unset_env_vars, &{&1, System.get_env(&1)})
    Enum.each(unset_env_vars, &System.delete_env/1)

    try do
      # The parent VM's own code path is never mutated (Code.prepend_path and
      # Code.delete_path were tried and, even cleaned up in `after`, observably
      # corrupted unrelated peer-boot tests running in the same suite). The
      # peer gets its own `-pa` list: the parent's current path plus whatever
      # ebin directories its dependency closure needs that aren't already on it.
      existing_paths = :code.get_path()
      extra_paths = web_ebin_closure() -- existing_paths
      paths = extra_paths ++ existing_paths
      {:ok, peer, _node} = :peer.start_link(%{connection: :standard_io, args: [~c"-pa" | paths]})

      try do
        :ok = :peer.call(peer, Application, :load, [:alchemy_core])
        :ok = :peer.call(peer, Application, :load, [:alchemy_web])

        omit_nested_keys = Keyword.get(opts, :omit_nested_keys, [])

        env =
          Enum.map(@web_env_apps, fn app ->
            all = Application.get_all_env(app)

            all =
              Enum.reduce(omit_nested_keys, all, fn {omit_app, key, nested_key}, acc ->
                if omit_app == app do
                  Keyword.update(acc, key, [], &Keyword.delete(&1, nested_key))
                else
                  acc
                end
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
      end
    after
      Enum.each(saved_env_vars, fn
        {name, nil} -> System.delete_env(name)
        {name, value} -> System.put_env(name, value)
      end)
    end
  end

  @doc """
  S8: resolves the `{:plugin, :alchemy_web}` `PluginWorkerSupervisor` subtree
  under `AlchemyCore.PluginSupervisor`. It kills only a live web child whose
  pid agrees with the `AlchemyWeb.Supervisor` registration, records each
  killed pid's `:DOWN` reason, and waits for a confirmed replacement or the
  subtree's `:DOWN`. Each kill/replacement cycle has 1,500 ms; after at most
  eight issued kills, the final subtree wait has 1,000 ms. `times` is the
  expected kill count, with up to four extra attempts for restart races.
  Returns `down`, `children`, `listener_alive`, `tcp_connect`, and diagnostic
  `issued_kills`. Runs inside the peer via `:peer.call/4`.
  """
  def observe_web_supervisor_crash(times \\ 4) do
    plugin_supervisor = Process.whereis(AlchemyCore.PluginSupervisor)
    listener = Process.whereis(AlchemyCore.TcpListener)
    web_supervisor = Module.concat(["AlchemyWeb", "Supervisor"])

    [{_, subtree, :supervisor, _}] =
      plugin_supervisor
      |> Supervisor.which_children()
      |> Enum.filter(fn {id, _pid, _type, _mods} -> id == {:plugin, :alchemy_web} end)

    subtree_ref = Process.monitor(subtree)
    max_kills = min(times + 4, 8)

    {down, issued_kills} =
      await_replacement(subtree, subtree_ref, web_supervisor, max_kills, 0, [])

    %{
      down: down,
      children: Supervisor.which_children(plugin_supervisor),
      listener_alive: is_pid(listener) and Process.alive?(listener),
      tcp_connect: tcp_connect?(listener),
      issued_kills: issued_kills
    }
  end

  defp await_replacement(subtree, subtree_ref, name, max_kills, issued, exits)
       when issued == max_kills do
    receive do
      {:DOWN, ^subtree_ref, :process, ^subtree, reason} ->
        {{:down, reason}, issued}
    after
      1_000 ->
        case subtree_down_now(subtree, subtree_ref) do
          {:down, reason} -> {{:down, reason}, issued}
          :alive -> raise_web_wait_failure(:kill_cap, subtree, name, issued, exits)
        end
    end
  end

  defp await_replacement(subtree, subtree_ref, name, max_kills, issued, exits) do
    deadline = System.monotonic_time(:millisecond) + 1_500
    await_replacement(subtree, subtree_ref, name, max_kills, issued, exits, deadline)
  end

  defp await_replacement(subtree, subtree_ref, name, max_kills, issued, exits, deadline) do
    case await_web_child(subtree, subtree_ref, name, deadline, issued, exits) do
      {:down, reason} ->
        {{:down, reason}, issued}

      {:child, pid} ->
        ref = Process.monitor(pid)

        # Recheck after monitoring: a child confirmed by the parent can die
        # before the observer gets to issue its kill.
        if Process.alive?(pid) and Process.whereis(name) == pid do
          if remaining_ms(deadline) == 0 do
            Process.demonitor(ref, [:flush])

            case subtree_down_now(subtree, subtree_ref) do
              {:down, reason} -> {{:down, reason}, issued}
              :alive -> raise_web_wait_failure(:cycle_timeout, subtree, name, issued, exits)
            end
          else
            Process.exit(pid, :kill)

            {reason, subtree_down} =
              await_web_kill(subtree, subtree_ref, name, pid, ref, deadline, issued + 1, exits)

            exits = [{pid, reason} | exits]

            if subtree_down do
              {{:down, subtree_down}, issued + 1}
            else
              await_replacement(subtree, subtree_ref, name, max_kills, issued + 1, exits)
            end
          end
        else
          if Process.alive?(pid) do
            Process.demonitor(ref, [:flush])
            await_replacement(subtree, subtree_ref, name, max_kills, issued, exits, deadline)
          else
            receive do
              {:DOWN, ^ref, :process, ^pid, reason} ->
                await_replacement(
                  subtree,
                  subtree_ref,
                  name,
                  max_kills,
                  issued,
                  [{pid, reason} | exits],
                  deadline
                )

              {:DOWN, ^subtree_ref, :process, ^subtree, reason} ->
                Process.demonitor(ref, [:flush])
                {{:down, reason}, issued}
            after
              remaining_ms(deadline) ->
                Process.demonitor(ref, [:flush])

                case subtree_down_now(subtree, subtree_ref) do
                  {:down, reason} -> {{:down, reason}, issued}
                  :alive -> raise_web_wait_failure(:stale_child, subtree, name, issued, exits)
                end
            end
          end
        end
    end
  end

  defp await_web_child(subtree, subtree_ref, name, deadline, issued, exits) do
    case subtree_down_now(subtree, subtree_ref) do
      {:down, reason} ->
        {:down, reason}

      :alive ->
        child = web_child_pid(subtree, max(remaining_ms(deadline), 1))
        registered = Process.whereis(name)

        # The which_children call can overlap the subtree's exit. Its monitor
        # takes precedence over both a child snapshot and the cycle deadline.
        case subtree_down_now(subtree, subtree_ref) do
          {:down, reason} ->
            {:down, reason}

          :alive when child == :subtree_gone ->
            receive do
              {:DOWN, ^subtree_ref, :process, ^subtree, reason} -> {:down, reason}
            end

          :alive ->
            if is_pid(child) and child == registered and Process.alive?(child) do
              {:child, child}
            else
              if remaining_ms(deadline) == 0 do
                case subtree_down_now(subtree, subtree_ref) do
                  {:down, reason} ->
                    {:down, reason}

                  :alive ->
                    raise_web_wait_failure(:replacement_timeout, subtree, name, issued, exits)
                end
              else
                receive do
                  {:DOWN, ^subtree_ref, :process, ^subtree, reason} -> {:down, reason}
                after
                  0 -> await_web_child(subtree, subtree_ref, name, deadline, issued, exits)
                end
              end
            end
        end
    end
  end

  defp await_web_kill(subtree, subtree_ref, name, pid, ref, deadline, issued, exits) do
    receive do
      {:DOWN, ^ref, :process, ^pid, reason} ->
        {reason, nil}

      {:DOWN, ^subtree_ref, :process, ^subtree, reason} ->
        killed_reason =
          receive do
            {:DOWN, ^ref, :process, ^pid, killed_reason} -> killed_reason
          after
            0 -> :down_pending
          end

        Process.demonitor(ref, [:flush])
        {killed_reason, reason}
    after
      remaining_ms(deadline) ->
        case subtree_down_now(subtree, subtree_ref) do
          {:down, reason} ->
            killed_reason =
              receive do
                {:DOWN, ^ref, :process, ^pid, killed_reason} -> killed_reason
              after
                0 -> :down_pending
              end

            Process.demonitor(ref, [:flush])
            {killed_reason, reason}

          :alive ->
            raise_web_wait_failure(:kill_timeout, subtree, name, issued, [
              {pid, :down_pending} | exits
            ])
        end
    end
  end

  defp subtree_down_now(subtree, subtree_ref) do
    receive do
      {:DOWN, ^subtree_ref, :process, ^subtree, reason} -> {:down, reason}
    after
      0 ->
        if Process.alive?(subtree) do
          :alive
        else
          receive do
            {:DOWN, ^subtree_ref, :process, ^subtree, reason} -> {:down, reason}
          end
        end
    end
  end

  defp web_child_pid(subtree, timeout) do
    case List.keyfind(
           GenServer.call(subtree, :which_children, timeout),
           {:alchemy_web, AlchemyWeb.Supervisor},
           0
         ) do
      {_, pid, _, _} -> pid
      nil -> nil
    end
  catch
    :exit, {:noproc, _} -> :subtree_gone
    :exit, {:timeout, _} -> nil
    :exit, reason -> {:which_children_exit, reason}
  end

  defp raise_web_wait_failure(cause, subtree, name, issued, exits) do
    raise "web supervisor observation #{cause}: issued_kills=#{issued}, " <>
            "exit_reasons=#{inspect(Enum.reverse(exits))}, " <>
            "child=#{inspect(web_child_pid(subtree, 500))}, registered=#{inspect(Process.whereis(name))}"
  end

  defp remaining_ms(deadline) do
    max(deadline - System.monotonic_time(:millisecond), 0)
  end

  defp tcp_connect?(listener) when is_pid(listener) do
    {:ok, port} = apply(AlchemyCore.TcpListener, :port, [])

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
  Issues `GET path` against the real web endpoint from inside the calling
  process. Must be run via `:peer.call/4` (or from inside a peer already),
  never from the parent test VM: the parent's pruned code path is missing
  parts of `:inets` (`:http_util.timestamp/0` undefined), while the peer
  booted with the full `alchemy_web` ebin closure has the real thing.
  Returns the raw `:httpc.request/4` result,
  `{:ok, {{protocol, status, reason}, headers, body}}`.
  """
  def peer_http_get(path \\ "/health") do
    {:ok, _} = Application.ensure_all_started(:inets)
    endpoint = Module.concat(["AlchemyWeb", "Endpoint"])
    bandit_phoenix_adapter = Module.concat([Bandit, PhoenixAdapter])
    {:ok, {ip, port}} = apply(bandit_phoenix_adapter, :server_info, [endpoint, :http])
    url = ~c"http://#{:inet.ntoa(ip)}:#{port}#{path}"
    :httpc.request(:get, {url, []}, [], [])
  end

  @doc """
  S5: the whole `/health` side-effect observation, run inside the peer as a
  single function (and in a single process, for the Ecto sandbox checkout)
  so none of its steps race the peer being stopped. In order:

    1. put `Alchemy.Repo`'s sandbox in `:manual` mode and check out this
       process, then `AlchemyCore.Notifier.pause/0`.
    2. snapshot `Notifier.metrics/0` and `SessionRoutes`'s bindings ("before").
    3. attach telemetry for `[:alchemy, :repo, :query]` and the event-bus
       subscriber `:failed`/`:dropped` events, and set a `:call` trace
       pattern on `AlchemyCore.EventBus.dispatch/2` that is only *enabled*
       (via a `[:bandit, :request, :start]` handler, which runs in the
       connection process itself, so `self()` there is the connection pid)
       for the one connection process that serves this request - never a
       blanket `:all` trace, so background work (the peer's own unpaused
       pollers, `TickScheduler`) cannot produce a false failure.
    4. issue `GET #{"/health"}` against the endpoint's own bound port, from
       inside the peer, so the whole window is one local call, by
       delegating to `peer_http_get/1`.
    5. detach telemetry/trace, drain whatever messages arrived, then
       snapshot metrics/bindings again ("after").

  Raises (rather than silently returning an empty list) if draining the
  dispatch trace cannot settle within the drain window, since a hidden
  real call must fail this scenario, not pass it.
  """
  def observe_health_request(path \\ "/health") do
    main_pid = self()

    AlchemyCore.Notifier.pause()
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Alchemy.Repo, :manual)
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Alchemy.Repo)

    {:ok, before_metrics} = AlchemyCore.Notifier.metrics()
    before_bindings = :sys.get_state(AlchemyCore.Notifier.SessionRoutes).bindings

    :erlang.trace_pattern({AlchemyCore.EventBus, :dispatch, 2}, [], [:local])

    handler_id = make_ref()
    bandit_handler = {:health_obs_bandit, handler_id}
    repo_handler = {:health_obs_repo, handler_id}
    bus_handler = {:health_obs_bus, handler_id}

    :telemetry.attach(
      bandit_handler,
      [:bandit, :request, :start],
      fn _event, _measurements, _metadata, _config ->
        conn_pid = self()
        :erlang.trace(conn_pid, true, [:call, {:tracer, main_pid}])
        send(main_pid, {:connection_pid, handler_id, conn_pid})
      end,
      nil
    )

    :telemetry.attach(
      repo_handler,
      [:alchemy, :repo, :query],
      fn _event, _measurements, _metadata, _config ->
        send(main_pid, {:repo_query, handler_id})
      end,
      nil
    )

    :telemetry.attach_many(
      bus_handler,
      [
        [:alchemy, :event_bus, :subscriber, :failed],
        [:alchemy, :event_bus, :subscriber, :dropped]
      ],
      fn event, _measurements, _metadata, _config ->
        send(main_pid, {:bus_event, handler_id, event})
      end,
      nil
    )

    http_result =
      try do
        peer_http_get(path)
      after
        :telemetry.detach(bandit_handler)
        :telemetry.detach(repo_handler)
        :telemetry.detach(bus_handler)

        case drain_connection_pid(handler_id) do
          pid when is_pid(pid) -> :erlang.trace(pid, false, [:call])
          nil -> :ok
        end
      end

    dispatches = drain_dispatch_calls([])
    repo_events = drain_tagged(:repo_query, handler_id, [])
    bus_events = drain_tagged(:bus_event, handler_id, [])

    {:ok, after_metrics} = AlchemyCore.Notifier.metrics()
    after_bindings = :sys.get_state(AlchemyCore.Notifier.SessionRoutes).bindings

    %{
      http_result: http_result,
      dispatches: dispatches,
      repo_events: repo_events,
      bus_events: bus_events,
      before_metrics: before_metrics,
      after_metrics: after_metrics,
      before_bindings: before_bindings,
      after_bindings: after_bindings
    }
  end

  defp drain_connection_pid(handler_id) do
    receive do
      {:connection_pid, ^handler_id, pid} -> pid
    after
      50 -> nil
    end
  end

  defp drain_dispatch_calls(acc) do
    receive do
      {:trace, pid, :call, {AlchemyCore.EventBus, :dispatch, args}} ->
        drain_dispatch_calls([{pid, args} | acc])
    after
      200 -> Enum.reverse(acc)
    end
  end

  defp drain_tagged(tag, handler_id, acc) do
    receive do
      {^tag, ^handler_id} -> drain_tagged(tag, handler_id, [:event | acc])
      {^tag, ^handler_id, event} -> drain_tagged(tag, handler_id, [event | acc])
    after
      50 -> Enum.reverse(acc)
    end
  end

  @web_app_dir Path.join(@root, "apps/alchemy_web")
  @compiled_once_key {__MODULE__, :web_compiled_once}

  # `mix test` run from apps/alchemy_core alone never compiles the sibling
  # alchemy_web app (core must not depend on it), so with_web_peer/2 must
  # compile it itself. Compiles at most once per test VM (persistent_term
  # guard) and never touches this (parent) VM's own code path - only the
  # peer's `-pa` list sees the result, via web_ebin_closure/0 below.
  defp ensure_web_compiled_once! do
    unless :persistent_term.get(@compiled_once_key, false) do
      {output, status} =
        System.cmd("mix", ["compile", "--no-deps-check"],
          cd: @web_app_dir,
          env: [{"MIX_ENV", "test"}],
          stderr_to_stdout: true
        )

      unless status == 0, do: raise("mix compile of alchemy_web failed:\n#{output}")
      :persistent_term.put(@compiled_once_key, true)
    end

    :ok
  end

  defp web_ebin_closure do
    :alchemy_web
    |> expand_app_closure(MapSet.new())
    |> MapSet.to_list()
    |> Enum.map(&Path.join(@build_lib, "#{&1}/ebin"))
    |> Enum.filter(&File.dir?/1)
    |> Enum.map(&String.to_charlist/1)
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
