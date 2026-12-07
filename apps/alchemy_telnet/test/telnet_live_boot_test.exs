defmodule AlchemyTelnet.LiveBootTest do
  use ExUnit.Case, async: false
  @manifest Module.concat([AlchemyTelnet, Manifest])

  test "S8 configured plugin negotiates over a real TCP socket" do
    assert %{id: :telnet} = apply(@manifest, :manifest, [])
    mud_port = Application.fetch_env!(:alchemy_core, :mud_port)
    assert mud_port == String.to_integer(System.fetch_env!("MUD_PORT"))
    assert {:ok, precheck} = :gen_tcp.listen(mud_port, [:binary, active: false, reuseaddr: true])
    :ok = :gen_tcp.close(precheck)

    AlchemyTelnet.TestPeer.with_live_peer(
      [
        {:alchemy_core, AlchemyCore.TcpListener,
         [port: mud_port, connection: [protocol_handlers: [:telnet_baseline]]]}
      ],
      fn _peer, result, listener ->
        assert {:ok, _} = result
        assert is_pid(listener)
        {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)
        assert :ok = :gen_tcp.send(socket, <<255, 253, 3>>)
        assert {:ok, <<255, 251, 3>>} = :gen_tcp.recv(socket, 3, 2_000)
        assert :ok = :gen_tcp.send(socket, <<255, 253, 0>>)
        assert {:ok, <<255, 251, 0>>} = :gen_tcp.recv(socket, 3, 2_000)
        :ok = :gen_tcp.close(socket)
      end
    )
  end
end
