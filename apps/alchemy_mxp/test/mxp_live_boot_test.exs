defmodule AlchemyMxp.LiveBootTest do
  use ExUnit.Case, async: false

  alias AlchemyMxp.{TestPeer, TestSession, TestWire}

  test "S9 assigned MUD_PORT negotiates MXP, tags while active, and falls back after disable" do
    mud_port = System.fetch_env!("MUD_PORT")
    assert mud_port =~ ~r/^\d+$/
    port = String.to_integer(mud_port)
    assert port == Application.fetch_env!(:alchemy_core, :mud_port)
    assert port in 1..65_535

    case :gen_tcp.listen(port, [:binary, active: false, reuseaddr: true]) do
      {:ok, precheck} ->
        :ok = :gen_tcp.close(precheck)

      {:error, reason} ->
        flunk("MUD_PORT #{port} is busy (#{inspect(reason)})")
    end

    TestPeer.with_live_peer(
      [
        {:alchemy_core, AlchemyCore.TcpListener,
         [
           port: port,
           connection: [protocol_handlers: [:mxp], session: TestSession]
         ]}
      ],
      fn _peer, result, listener ->
        assert {:ok, _} = result
        assert is_pid(listener)

        {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false], 2_000)

        try do
          assert recv_exact(socket, 3) == TestWire.will()
          assert :ok = :gen_tcp.send(socket, TestWire.do_bytes())

          active = TestWire.start_bytes() <> TestSession.active_bytes()
          assert recv_exact(socket, byte_size(active)) == active

          assert :ok = :gen_tcp.send(socket, TestWire.dont())
          disabled = TestWire.wont() <> TestSession.inactive_bytes()
          assert recv_exact(socket, byte_size(disabled)) == disabled

          assert :ok = :gen_tcp.send(socket, TestWire.do_bytes())
          renewed = TestWire.reenable() <> TestSession.active_bytes()
          assert recv_exact(socket, byte_size(renewed)) == renewed
          assert {:error, :timeout} = :gen_tcp.recv(socket, 1, 50)
        after
          :gen_tcp.close(socket)
        end
      end
    )
  end

  defp recv_exact(socket, count), do: recv_exact(socket, count, <<>>)
  defp recv_exact(_socket, count, acc) when byte_size(acc) == count, do: acc

  defp recv_exact(socket, count, acc) do
    remaining = count - byte_size(acc)
    assert remaining > 0
    assert {:ok, bytes} = :gen_tcp.recv(socket, remaining, 2_000)
    recv_exact(socket, count, acc <> bytes)
  end
end
