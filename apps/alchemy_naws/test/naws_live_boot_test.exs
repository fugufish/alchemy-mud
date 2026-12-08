defmodule AlchemyNaws.LiveBootTest do
  use ExUnit.Case, async: false
  @manifest Module.concat([AlchemyNaws, Manifest])

  test "S9 configured plugin delivers NAWS over a real socket" do
    assert %{id: :naws} = apply(@manifest, :manifest, [])
    mud_port = Application.fetch_env!(:alchemy_core, :mud_port)
    assert mud_port == String.to_integer(System.fetch_env!("MUD_PORT"))
    assert {:ok, precheck} = :gen_tcp.listen(mud_port, [:binary, active: false, reuseaddr: true])
    :ok = :gen_tcp.close(precheck)

    AlchemyNaws.TestPeer.with_live_peer(
      [
        {:alchemy_core, AlchemyCore.TcpListener,
         [
           port: mud_port,
           connection: [protocol_handlers: [:naws], session: AlchemyNaws.TestCapture]
         ]}
      ],
      fn peer, result, listener ->
        assert {:ok, _} = result
        assert is_pid(listener)
        assert {:ok, _} = :peer.call(peer, AlchemyNaws.TestCapture, :start_link, [])
        {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)
        assert {:ok, <<255, 253, 31>>} = :gen_tcp.recv(socket, 3, 2_000)
        assert :ok = :gen_tcp.send(socket, <<255, 251, 31>>)
        assert :ok = :gen_tcp.send(socket, <<255, 250, 31, 0, 80, 0, 24, 255, 240>>)

        assert {:naws, %{width: 80, height: 24}} in await_frames(
                 peer,
                 System.monotonic_time(:millisecond) + 1_000
               )

        :ok = :gen_tcp.close(socket)
      end
    )
  end

  defp await_frames(peer, deadline) do
    frames = :peer.call(peer, AlchemyNaws.TestCapture, :frames, [])

    if {:naws, %{width: 80, height: 24}} in frames or
         System.monotonic_time(:millisecond) >= deadline do
      frames
    else
      Process.sleep(20)
      await_frames(peer, deadline)
    end
  end
end
