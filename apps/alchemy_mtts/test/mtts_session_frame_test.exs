defmodule AlchemyMtts.SessionFrameTest do
  use ExUnit.Case, async: true
  import AlchemyMtts.Wire
  alias AlchemyCore.TestPipeline

  test "S11 the happy path delivers exactly one MTTS frame after the cycle ends" do
    {wire, conn} = open(handlers: [{handler(), notify: self()}])

    start_cycle(wire, ["Mudlet", "XTERM-256COLOR", "MTTS 13"])
    refute_received {:session_frame, ^conn, {:mtts, _}}

    assert :ok = TestPipeline.send_bytes(wire, is("MTTS 13"))
    assert {:mtts, result} = next_frame(conn)
    assert result.client_name == "Mudlet"
    assert result.terminal_type == "XTERM-256COLOR"
    assert result.bitvector == 13
    assert result.flags == apply(flags(), :decode, [13])
    assert result.raw == ["Mudlet", "XTERM-256COLOR", "MTTS 13"]

    assert_line(wire, conn, "look")
    refute_received {:session_frame, ^conn, _}
  end
end
