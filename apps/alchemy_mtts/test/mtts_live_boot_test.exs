defmodule AlchemyMtts.LiveBootTest do
  use ExUnit.Case, async: false
  import AlchemyMtts.Wire
  @moduletag :live_boot
  @manifest Module.concat([AlchemyMtts, Manifest])

  test "S14 the configured plugin runs the MTTS cycle over a real TCP socket" do
    assert_loaded!(@manifest)
    assert %{id: :mtts} = apply(@manifest, :manifest, [])
    mud_port = Application.fetch_env!(:alchemy_core, :mud_port)
    assert mud_port == String.to_integer(System.fetch_env!("MUD_PORT"))
    assert {:ok, precheck} = :gen_tcp.listen(mud_port, [:binary, active: false, reuseaddr: true])
    :ok = :gen_tcp.close(precheck)

    AlchemyMtts.TestPeer.with_live_peer(
      [:alchemy_mtts],
      [
        {:alchemy_core, AlchemyCore.TcpListener,
         [port: mud_port, connection: [protocol_handlers: [:mtts]]]}
      ],
      fn _peer, result, listener ->
        assert {:ok, _} = result
        assert is_pid(listener)
        {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)

        expect = fn bytes ->
          assert {:ok, ^bytes} = :gen_tcp.recv(socket, byte_size(bytes), 2_000)
        end

        expect.(do24())
        assert :ok = :gen_tcp.send(socket, will24())
        expect.(send24())

        for payload <- ["Mudlet", "xterm", "MTTS 13"] do
          assert :ok = :gen_tcp.send(socket, is(payload))
          expect.(send24())
        end

        assert :ok = :gen_tcp.send(socket, is("MTTS 13"))
        assert {:error, :timeout} = :gen_tcp.recv(socket, 0, 300)
        :ok = :gen_tcp.close(socket)
      end
    )
  end
end
