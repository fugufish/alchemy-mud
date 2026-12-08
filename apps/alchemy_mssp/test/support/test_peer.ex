defmodule AlchemyMssp.TestPeer do
  @moduledoc false

  def with_live_peer(overrides, callback) when is_function(callback, 3) do
    paths = :code.get_path()
    {:ok, peer, _node} = :peer.start_link(%{connection: :standard_io, args: [~c"-pa" | paths]})

    try do
      :ok = :peer.call(peer, Application, :load, [:alchemy_core])
      :ok = :peer.call(peer, Application, :load, [:alchemy_mssp])

      env =
        [
          :alchemy_core,
          :alchemy_runtime,
          :alchemy_mssp,
          :logger,
          :ecto,
          :ecto_sql,
          :postgrex,
          :db_connection
        ]
        |> Enum.map(fn app -> {app, Application.get_all_env(app)} end)

      :ok = :peer.call(peer, Application, :put_all_env, [env])

      Enum.each(overrides, fn {app, key, value} ->
        existing = :peer.call(peer, Application, :get_env, [app, key])
        :ok = :peer.call(peer, Application, :put_env, [app, key, deep_merge(existing, value)])
      end)

      :ok = :peer.call(peer, Logger, :configure, [[level: :warning]])
      :ok = :peer.call(peer, Application, :put_env, [:alchemy_runtime, :plugins, [:alchemy_mssp]])
      result = :peer.call(peer, Application, :ensure_all_started, [:alchemy_core], 30_000)
      listener = :peer.call(peer, Process, :whereis, [AlchemyCore.TcpListener])
      callback.(peer, result, listener)
    after
      :peer.stop(peer)
    end
  end

  defp deep_merge(old, new) when is_list(old) and is_list(new) do
    if Keyword.keyword?(old) and Keyword.keyword?(new),
      do: Keyword.merge(old, new, fn _, left, right -> deep_merge(left, right) end),
      else: new
  end

  defp deep_merge(_, new), do: new
end
