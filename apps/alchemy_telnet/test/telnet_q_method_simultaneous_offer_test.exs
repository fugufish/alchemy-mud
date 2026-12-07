defmodule AlchemyTelnet.QMethodSimultaneousOfferTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.{Connection, TestPipeline}
  @handler Module.concat([AlchemyTelnet, Handler])

  for {offer, peer, reply, side, event} <- [
        {{:will, 0}, <<255, 253, 0>>, <<255, 251, 0>>, :local, {:do, 0}},
        {{:do, 0}, <<255, 251, 0>>, <<255, 253, 0>>, :remote, {:will, 0}}
      ] do
    test "S5 crossed offer #{inspect(offer)} settles without reply loop" do
      wire =
        TestPipeline.open(:test_transport,
          handlers: [{@handler, offer: [unquote(Macro.escape(offer))], notify: self()}],
          session: {AlchemyCore.TestSession, notify: self()}
        )

      conn = TestPipeline.conn_pid(wire)
      assert {:ok, unquote(reply)} = TestPipeline.recv(wire)
      assert :ok = TestPipeline.send_bytes(wire, unquote(peer))
      assert :ok = TestPipeline.send_bytes(wire, unquote(peer))
      assert {:timeout, _} = catch_exit(TestPipeline.recv(wire, 300))
      assert_receive {:alchemy_telnet, :negotiated, unquote(event), {:yes, :empty}}
      assert Connection.info(conn).options[0][unquote(side)] == :yes
    end
  end
end
