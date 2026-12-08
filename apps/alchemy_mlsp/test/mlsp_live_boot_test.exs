defmodule AlchemyMlsp.LiveBootTest do
  use ExUnit.Case, async: false
  import AlchemyMlsp.Wire
  @moduletag :live_boot
  @mlsp Module.concat(["AlchemyMlsp"])

  test "S7 live MTTS frame enables MSLP output on the same socket" do
    mud_port = Application.fetch_env!(:alchemy_core, :mud_port)
    assert mud_port == String.to_integer(System.fetch_env!("MUD_PORT"))
    assert {:ok, precheck} = :gen_tcp.listen(mud_port, [:binary, active: false, reuseaddr: true])
    :ok = :gen_tcp.close(precheck)

    AlchemyMlsp.TestPeer.with_live_peer(
      [:alchemy_mtts, :alchemy_mlsp],
      [
        {:alchemy_core, AlchemyCore.TcpListener,
         [
           port: mud_port,
           connection: [protocol_handlers: [:mtts], session: AlchemyMlsp.LiveSession]
         ]}
      ],
      fn peer, result, listener ->
        assert {:ok, _} = result
        assert is_pid(listener)
        assert :peer.call(peer, Code, :ensure_loaded?, [AlchemyMtts.Handler]) == true
        {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)

        expect = fn bytes ->
          assert {:ok, ^bytes} = :gen_tcp.recv(socket, byte_size(bytes), 2_000)
        end

        expect.(do24())
        assert :ok = :gen_tcp.send(socket, will24())
        expect.(send24())

        for payload <- ["Mudlet", "xterm", "MTTS 1037"] do
          assert :ok = :gen_tcp.send(socket, is(payload))
          expect.(send24())
        end

        assert :ok = :gen_tcp.send(socket, is("MTTS 1037"))
        expect.("MSLP true\r\n" <> link_bytes({:send, "(click me)", "say Hello World!"}))

        menu =
          {:menu, "shopping list",
           [
             {"a tasty donut", "buy donut"},
             {"a loaf of bread", "buy bread"},
             {"a big tomato", "buy tomato"}
           ]}

        assert :ok = :peer.call(peer, @mlsp, :send, [AlchemyMlsp.LiveSession, menu])
        expect.(link_bytes(menu))
        :ok = :gen_tcp.close(socket)
      end
    )
  end
end
