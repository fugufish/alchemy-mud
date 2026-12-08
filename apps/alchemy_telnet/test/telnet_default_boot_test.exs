defmodule AlchemyTelnet.DefaultBootTest do
  # T57 S2: the default listener loads :telnet_baseline and sends the shipped offer.
  use ExUnit.Case, async: false
  alias AlchemyCore.TestPipeline

  @root Path.expand("../../..", __DIR__)
  @offer [{:will, 3}, {:will, 0}]
  @offer_bytes <<255, 251, 3, 255, 251, 0>>

  test "default listener loads telnet_baseline and negotiates configured offers" do
    config_exs = File.read!(Path.join(@root, "config/config.exs"))
    assert config_exs =~ "config :alchemy_runtime, :plugins, [:alchemy_telnet]"
    assert config_exs =~ "protocol_handlers: [:telnet_baseline]"
    assert config_exs =~ "%{module: AlchemyTelnet.Handler, offer: [{:will, 3}, {:will, 0}]}"

    mud_port = Application.fetch_env!(:alchemy_core, :mud_port)
    assert mud_port == String.to_integer(System.fetch_env!("MUD_PORT"))
    assert :ok = AlchemyTelnet.TestPeer.await_port_free(mud_port)

    wire =
      TestPipeline.open(:test_transport,
        handlers: [{AlchemyTelnet.Handler, offer: @offer, notify: self()}],
        session: {AlchemyCore.TestSession, notify: self()}
      )

    assert recv_exactly(wire, byte_size(@offer_bytes)) == @offer_bytes
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 3>>)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 0>>)
    assert_receive {:alchemy_telnet, :negotiated, {:do, 3}, {:yes, :empty}}
    assert_receive {:alchemy_telnet, :negotiated, {:do, 0}, {:yes, :empty}}
    # One silence check only: a timed-out TestTransport.recv/2 leaves a stale
    # receiver that could swallow a later reply.
    assert {:timeout, _} = catch_exit(TestPipeline.recv(wire, 200))

    AlchemyTelnet.TestPeer.with_collected_peer(
      [
        {:alchemy_core, AlchemyCore.TcpListener,
         [
           port: mud_port,
           connection: [
             protocol_handlers: [:telnet_baseline],
             handlers: [%{module: AlchemyTelnet.Handler, offer: @offer}]
           ]
         ]}
      ],
      fn peer, result, listener, collector ->
        assert {:ok, _} = result
        assert is_pid(listener)
        {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)

        try do
          assert {:ok, @offer_bytes} = :gen_tcp.recv(socket, byte_size(@offer_bytes), 2_000)
          assert :ok = :gen_tcp.send(socket, <<255, 253, 3>>)
          assert {:error, :timeout} = :gen_tcp.recv(socket, 0, 200)
          assert :ok = :gen_tcp.send(socket, <<255, 253, 0>>)
          assert {:error, :timeout} = :gen_tcp.recv(socket, 0, 200)

          assert :peer.call(peer, AlchemyTelnet.NotifyCollector, :messages, [collector]) == [
                   {:alchemy_telnet, :negotiated, {:do, 3}, {:yes, :empty}},
                   {:alchemy_telnet, :negotiated, {:do, 0}, {:yes, :empty}}
                 ]
        after
          :gen_tcp.close(socket)
        end
      end
    )
  end

  # Each offer is its own write, so read until `size` bytes or the deadline.
  defp recv_exactly(wire, size, timeout_ms \\ 2_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    recv_until(wire, size, deadline, <<>>)
  end

  defp recv_until(_wire, size, _deadline, acc) when byte_size(acc) >= size, do: acc

  defp recv_until(wire, size, deadline, acc) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)
    {:ok, bytes} = TestPipeline.recv(wire, remaining)
    recv_until(wire, size, deadline, acc <> bytes)
  end
end
