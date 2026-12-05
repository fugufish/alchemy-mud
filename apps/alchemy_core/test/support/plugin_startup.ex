defmodule AlchemyCore.TestPluginStartup do
  @moduledoc false

  alias AlchemyCore.TestFixtures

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
