defmodule AlchemyMssp.RefusedTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.Connection
  alias AlchemyCore.TestPipeline
  alias AlchemyMssp.TestStatus
  alias AlchemyMssp.TestWire

  @handler Module.concat([AlchemyMssp, Handler])

  test "S4 DONT answering the offer sends no SB and leaves option 70 off" do
    opts = TestWire.opts(TestStatus.start(3, 1_700_000_000))
    wire = TestWire.open([{@handler, opts}])
    conn = TestPipeline.conn_pid(wire)
    assert {:ok, <<255, 251, 70>>} = TestWire.recv_exact(wire, 3)

    assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 70>>)
    assert :ok = TestWire.refute_bytes(wire, 300)
    assert Connection.info(conn).options[70].local == :no
    assert_receive {:alchemy_mssp, :negotiated, {:dont, 70}}
  end

  test "S4 an unanswered WILL 70 times out without an SB" do
    opts = TestWire.opts(TestStatus.start(3, 1_700_000_000))
    wire = TestWire.open([{@handler, opts}], negotiation_timeout_ms: 200)
    conn = TestPipeline.conn_pid(wire)
    assert {:ok, <<255, 251, 70>>} = TestWire.recv_exact(wire, 3)

    assert :ok = TestWire.refute_bytes(wire, 600)
    assert_receive {:alchemy_mssp, :negotiated, {:timeout, 70}}, 2_000
    assert Connection.info(conn).options[70].local == :no
  end
end
