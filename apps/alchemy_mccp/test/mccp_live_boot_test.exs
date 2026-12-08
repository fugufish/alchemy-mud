defmodule AlchemyMccp.LiveBootTest do
  use ExUnit.Case, async: false
  @manifest Module.concat([AlchemyMccp, Manifest])

  test "S8 configured plugin sends the raw marker and inflatable live output over a real socket" do
    assert %{id: :mccp} = apply(@manifest, :manifest, [])
    mud_port = Application.fetch_env!(:alchemy_core, :mud_port)
    assert mud_port == String.to_integer(System.fetch_env!("MUD_PORT"))

    case :gen_tcp.listen(mud_port, [:binary, active: false, reuseaddr: true]) do
      {:ok, precheck} -> :ok = :gen_tcp.close(precheck)
      {:error, reason} -> flunk("MUD_PORT #{mud_port} busy: #{inspect(reason)}")
    end

    AlchemyMccp.TestPeer.with_live_peer(
      [
        {:alchemy_core, AlchemyCore.TcpListener,
         [
           port: mud_port,
           connection: [protocol_handlers: [:mccp], session: AlchemyMccp.TestTextSession]
         ]}
      ],
      fn peer, result, listener ->
        assert {:ok, _} = result
        assert is_pid(listener)
        assert :peer.call(peer, Process, :alive?, [listener])
        {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)

        try do
          assert recv_exact(socket, 3) == <<255, 251, 86>>
          assert :ok = :gen_tcp.send(socket, <<255, 253, 86>>)
          assert recv_exact(socket, 5) == <<255, 250, 86, 255, 240>>
          assert :ok = :gen_tcp.send(socket, "go\r\n")

          inflater = :zlib.open()
          :ok = :zlib.inflateInit(inflater)
          assert inflate_until(socket, inflater, "ok", <<>>) == "ok"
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

  defp inflate_until(socket, inflater, expected, plain) do
    assert {:ok, bytes} = :gen_tcp.recv(socket, 0, 2_000)
    plain = plain <> IO.iodata_to_binary(:zlib.inflate(inflater, bytes))
    assert byte_size(plain) <= byte_size(expected)

    if plain == expected,
      do: plain,
      else: inflate_until(socket, inflater, expected, plain)
  end
end
