defmodule AlchemyCharset.LiveBootTest do
  use ExUnit.Case, async: false

  @request <<255, 250, 42, 1, 32, "UTF-8", 32, "US-ASCII", 255, 240>>
  @accepted <<255, 250, 42, 2, "UTF-8", 255, 240>>

  test "S12 a live peer negotiates CHARSET and the session records the agreement" do
    mud_port = Application.fetch_env!(:alchemy_core, :mud_port)
    assert mud_port == String.to_integer(System.fetch_env!("MUD_PORT"))
    assert {:ok, precheck} = :gen_tcp.listen(mud_port, [:binary, active: false, reuseaddr: true])
    :ok = :gen_tcp.close(precheck)

    AlchemyCharset.TestPeer.with_live_peer(
      [
        {:alchemy_core, AlchemyCore.TcpListener,
         [
           port: mud_port,
           connection: [
             protocol_handlers: [:charset],
             session: AlchemyCharset.TestCapture
           ]
         ]}
      ],
      fn peer, result, _listener ->
        assert {:ok, _} = result
        assert {:ok, _} = :peer.call(peer, AlchemyCharset.TestCapture, :start_link, [])

        {:ok, socket} =
          :gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)

        buffer =
          await_bytes(socket, <<>>, &ordered?(&1, <<255, 251, 42>>, <<255, 253, 42>>), 2_000)

        assert :ok = :gen_tcp.send(socket, <<255, 253, 42>>)
        assert :ok = :gen_tcp.send(socket, <<255, 251, 42>>)
        buffer = await_bytes(socket, buffer, &String.contains?(&1, @request), 2_000)

        assert :ok = :gen_tcp.send(socket, <<255, 250, 42, 3, 255, 240>>)
        assert :ok = :gen_tcp.send(socket, <<255, 250, 42, 1, 32, "UTF-8", 255, 240>>)
        _buffer = await_bytes(socket, buffer, &String.contains?(&1, @accepted), 2_000)

        frames = poll_frames(peer)
        assert {:charset, %{status: :agreed, name: "UTF-8"}} in frames
        :ok = :gen_tcp.close(socket)
      end
    )
  end

  defp poll_frames(peer, attempts \\ 20) do
    frames = :peer.call(peer, AlchemyCharset.TestCapture, :frames, [])

    if attempts <= 1 or {:charset, %{status: :agreed, name: "UTF-8"}} in frames do
      frames
    else
      Process.sleep(50)
      poll_frames(peer, attempts - 1)
    end
  end

  defp await_bytes(socket, buffer, ready?, timeout) do
    read_until(socket, buffer, ready?, System.monotonic_time(:millisecond) + timeout)
  end

  defp read_until(socket, buffer, ready?, deadline) do
    if ready?.(buffer) do
      buffer
    else
      remaining = deadline - System.monotonic_time(:millisecond)
      assert remaining > 0, "timed out waiting for socket bytes, got #{inspect(buffer)}"
      assert {:ok, chunk} = :gen_tcp.recv(socket, 0, remaining)
      read_until(socket, buffer <> chunk, ready?, deadline)
    end
  end

  defp ordered?(buffer, first, second) do
    case :binary.split(buffer, first) do
      [_prefix, rest] -> :binary.match(rest, second) != :nomatch
      _other -> false
    end
  end
end
