defmodule AlchemyMssp.LiveBootTest do
  use ExUnit.Case, async: false

  alias AlchemyMssp.TestWire

  test "S12 a plain TCP client completes WILL DO SB on MUD_PORT" do
    mud_port = Application.fetch_env!(:alchemy_core, :mud_port)
    assert mud_port == String.to_integer(System.fetch_env!("MUD_PORT"))
    assert {:ok, precheck} = :gen_tcp.listen(mud_port, [:binary, active: false, reuseaddr: true])
    :ok = :gen_tcp.close(precheck)

    AlchemyMssp.TestPeer.with_live_peer(
      [
        {:alchemy_core, AlchemyCore.TcpListener,
         [port: mud_port, connection: [protocol_handlers: [:mssp]]]}
      ],
      fn peer, result, listener ->
        assert {:ok, _} = result
        assert is_pid(listener)

        {:ok, socket} =
          :gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)

        assert {:ok, <<255, 251, 70>>} = :gen_tcp.recv(socket, 3, 2_000)
        assert :ok = :gen_tcp.send(socket, <<255, 253, 70>>)
        assert {:ok, buffer} = TestWire.recv_until(socket, <<255, 240>>, 2_000)
        assert <<255, 250, 70, 1, "NAME", 2, _::binary>> = buffer

        parsed = TestWire.parse(TestWire.sb_body(buffer))
        assert {"PLAYERS", [players]} = List.keyfind(parsed, "PLAYERS", 0)
        assert {"UPTIME", [uptime]} = List.keyfind(parsed, "UPTIME", 0)
        assert players =~ ~r/^\d+$/
        assert uptime =~ ~r/^\d+$/

        started_at = :peer.call(peer, :persistent_term, :get, [{AlchemyMssp, :started_at}])
        assert String.to_integer(uptime) == started_at
        :ok = :gen_tcp.close(socket)
      end
    )
  end
end
