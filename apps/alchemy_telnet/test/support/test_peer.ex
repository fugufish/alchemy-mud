defmodule AlchemyTelnet.TestPeer do
  @moduledoc false

  @handler AlchemyTelnet.Handler

  def with_live_peer(overrides, callback) when is_function(callback, 3) do
    boot(overrides, fn _peer -> :ok end, fn peer, result, listener, :ok ->
      callback.(peer, result, listener)
    end)
  end

  # Like with_live_peer/2, but starts an AlchemyTelnet.NotifyCollector on the
  # peer and sets it as the direct handler's `notify:` before the listener
  # starts, because the listener copies handler opts when it boots.
  def with_collected_peer(overrides, callback) when is_function(callback, 4) do
    boot(overrides, &install_collector/1, callback)
  end

  defp boot(overrides, before_start, callback) do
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
        :ok = :peer.call(peer, Application, :put_env, [app, key, deep_merge(existing, value)])
      end)

      :ok = :peer.call(peer, Logger, :configure, [[level: :warning]])

      :ok =
        :peer.call(peer, Application, :put_env, [:alchemy_runtime, :plugins, [:alchemy_telnet]])

      extra = before_start.(peer)
      result = :peer.call(peer, Application, :ensure_all_started, [:alchemy_core], 30_000)
      listener = :peer.call(peer, Process, :whereis, [AlchemyCore.TcpListener])
      callback.(peer, result, listener, extra)
    after
      :peer.stop(peer)
    end
  end

  defp install_collector(peer) do
    listener_env =
      :peer.call(peer, Application, :get_env, [:alchemy_core, AlchemyCore.TcpListener, []])

    connection = Keyword.get(listener_env, :connection, [])
    handlers = Keyword.get(connection, :handlers, [])

    unless Enum.any?(handlers, &handler_map?/1) do
      raise ArgumentError,
            "with_collected_peer/2 needs a %{module: #{inspect(@handler)}} entry in the " <>
              "TcpListener connection's handlers: to set notify: on, got: #{inspect(handlers)}"
    end

    collector = :peer.call(peer, AlchemyTelnet.NotifyCollector, :start, [])

    handlers =
      Enum.map(handlers, fn
        %{module: @handler} = spec -> Map.put(spec, :notify, collector)
        spec -> spec
      end)

    listener_env =
      Keyword.put(listener_env, :connection, Keyword.put(connection, :handlers, handlers))

    :ok =
      :peer.call(peer, Application, :put_env, [
        :alchemy_core,
        AlchemyCore.TcpListener,
        listener_env
      ])

    collector
  end

  defp handler_map?(%{module: @handler}), do: true
  defp handler_map?(_), do: false

  defp deep_merge(old, new) when is_list(old) and is_list(new) do
    if Keyword.keyword?(old) and Keyword.keyword?(new),
      do: Keyword.merge(old, new, fn _, left, right -> deep_merge(left, right) end),
      else: new
  end

  defp deep_merge(_, new), do: new
end
