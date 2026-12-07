defmodule AlchemyMtts.CycleCaptureTest do
  use ExUnit.Case, async: true
  import AlchemyMtts.Wire

  test "S5 each non-terminal IS is captured in order and answered with SEND" do
    {wire, conn} = open(handlers: [{handler(), notify: self()}])

    step(wire, will24(), send24())
    step(wire, is("Mudlet"), send24())
    assert_receive {:alchemy_mtts, :captured, ["Mudlet"]}
    step(wire, is("XTERM-256COLOR"), send24())
    assert_receive {:alchemy_mtts, :captured, ["Mudlet", "XTERM-256COLOR"]}
    step(wire, is("MTTS 13"), send24())
    assert_receive {:alchemy_mtts, :captured, ["Mudlet", "XTERM-256COLOR", "MTTS 13"]}
    refute_received {:session_frame, ^conn, {:mtts, _}}
    refute_received {:alchemy_mtts, :closed, _, _}
  end

  test "S5 a line in the same chunk as an IS is still delivered and SEND still follows" do
    {wire, conn} = open(handlers: [{handler(), notify: self()}])

    step(wire, will24(), send24())
    step(wire, "x\r\n" <> is("Mudlet"), send24())
    assert_receive {:session_frame, ^conn, {:line, "x"}}
    assert_receive {:alchemy_mtts, :captured, ["Mudlet"]}
    refute_received {:session_frame, ^conn, {:mtts, _}}
  end
end
