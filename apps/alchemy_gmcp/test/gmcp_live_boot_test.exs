defmodule AlchemyGmcp.LiveBootTest do
  use ExUnit.Case, async: false
  import AlchemyGmcp.Wire, only: [will201: 0, do201: 0, sb: 1]

  @moduletag :live_boot
  @gmcp Module.concat(["AlchemyGmcp"])

  test "S9 configured plugin negotiates, decodes, and sends GMCP over a real socket" do
    assert function_exported?(Code.ensure_loaded!(@gmcp), :send, 3)
    mud_port = Application.fetch_env!(:alchemy_core, :mud_port)
    assert mud_port == String.to_integer(System.fetch_env!("MUD_PORT"))
    assert {:ok, precheck} = :gen_tcp.listen(mud_port, [:binary, active: false, reuseaddr: true])
    :ok = :gen_tcp.close(precheck)

    AlchemyGmcp.TestPeer.with_live_peer(
      [:alchemy_gmcp],
      [
        {:alchemy_core, AlchemyCore.TcpListener,
         [
           port: mud_port,
           connection: [protocol_handlers: [:gmcp], session: AlchemyGmcp.LiveEcho]
         ]}
      ],
      fn peer, result, _listener ->
        assert {:ok, _} = result
        {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)

        assert recv_exact(socket, will201()) == will201()
        assert :ok = :gen_tcp.send(socket, do201())
        assert :ok = :gen_tcp.send(socket, sb(~s(Core.Hello {"client":"live"})))

        reply = "GMCP Core.Hello\r\n" <> sb("Core.Ping")
        assert recv_exact(socket, reply) == reply

        assert :ok =
                 :peer.call(peer, @gmcp, :send, [
                   AlchemyGmcp.LiveEcho,
                   "Char.Vitals",
                   %{"hp" => 1}
                 ])

        vitals = sb(~s(Char.Vitals {"hp":1}))
        assert recv_exact(socket, vitals) == vitals
        :ok = :gen_tcp.close(socket)
      end
    )
  end

  defp recv_exact(socket, expected), do: recv_exact(socket, byte_size(expected), <<>>)

  defp recv_exact(_socket, count, bytes) when byte_size(bytes) == count, do: bytes

  defp recv_exact(socket, count, bytes) do
    case :gen_tcp.recv(socket, count - byte_size(bytes), 2_000) do
      {:ok, chunk} -> recv_exact(socket, count, bytes <> chunk)
      other -> flunk("expected #{count} bytes, got #{inspect(bytes)} then #{inspect(other)}")
    end
  end
end
