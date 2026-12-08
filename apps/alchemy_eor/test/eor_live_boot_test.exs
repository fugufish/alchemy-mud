defmodule AlchemyEor.LiveBootTest do
  use ExUnit.Case, async: false
  @manifest Module.concat([AlchemyEor, Manifest])

  test "S7 configured plugin sends a marked prompt over a real socket" do
    assert %{id: :eor} = apply(@manifest, :manifest, [])
    mud_port = Application.fetch_env!(:alchemy_core, :mud_port)
    assert mud_port == String.to_integer(System.fetch_env!("MUD_PORT"))

    case :gen_tcp.listen(mud_port, [:binary, active: false, reuseaddr: true]) do
      {:ok, precheck} -> :ok = :gen_tcp.close(precheck)
      {:error, _reason} -> flunk("MUD_PORT #{mud_port} busy")
    end

    AlchemyEor.TestPeer.with_live_peer(
      [
        {:alchemy_core, AlchemyCore.TcpListener,
         [
           port: mud_port,
           connection: [protocol_handlers: [:eor], session: AlchemyEor.TestPromptSession]
         ]}
      ],
      fn peer, result, listener ->
        assert {:ok, _} = result
        assert is_pid(listener)
        assert :peer.call(peer, Process, :alive?, [listener])
        {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)

        try do
          assert recv_exact(socket, 3) == <<255, 251, 25>>
          assert :ok = :gen_tcp.send(socket, <<255, 253, 25>>)
          assert :ok = :gen_tcp.send(socket, "go\r\n")
          assert recv_exact(socket, 3) == <<">", 255, 239>>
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
