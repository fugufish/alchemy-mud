defmodule AlchemyCore.PluginSupervisorBindFailureTest do
  # S7: when the real :alchemy_web endpoint's HTTP port is already bound by
  # another socket, core boot fails and the core TCP listener never starts.
  use ExUnit.Case, async: false

  alias AlchemyCore.TestPluginStartup

  @endpoint Module.concat(["AlchemyWeb", "Endpoint"])

  test "a bind failure in the real web endpoint aborts core boot before the TCP listener starts" do
    assert {:ok, busy_socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1}, active: false)

    try do
      {:ok, busy_port} = :inet.port(busy_socket)

      overrides = [
        {:alchemy_web, @endpoint, [http: [ip: {127, 0, 0, 1}, port: busy_port]]}
      ]

      secret = Base.encode64(:crypto.strong_rand_bytes(96))
      assert byte_size(secret) >= 64

      TestPluginStartup.with_web_peer(
        [env_overrides: overrides, set_env_vars: [{"SECRET_KEY_BASE", secret}]],
        fn peer, result ->
          assert {:error,
                  {:alchemy_core,
                   {{:shutdown, {:failed_to_start_child, AlchemyCore.PluginSupervisor, reason}},
                    _}}} =
                   result

          assert inspect(reason) =~ "eaddrinuse"
          refute inspect(reason) =~ "plugin_unavailable"
          assert :peer.call(peer, Process, :whereis, [AlchemyCore.TcpListener]) == nil
        end
      )
    after
      :gen_tcp.close(busy_socket)
    end
  end
end
