defmodule AlchemyMtts.DegradedWontTest do
  use ExUnit.Case, async: true
  import AlchemyMtts.Wire
  alias AlchemyCore.TestPipeline

  test "S8 WONT 24 reports an empty result in the same turn" do
    {wire, conn} = open(handlers: [{handler(), notify: self()}])

    assert :ok = TestPipeline.send_bytes(wire, wont24())
    assert_receive {:session_frame, ^conn, {:mtts, result}}, 500

    assert result == %{
             client_name: nil,
             terminal_type: nil,
             flags: %{},
             bitvector: nil,
             raw: []
           }

    assert_receive {:alchemy_mtts, :closed, :refused, ^result}
    assert_silent(wire, 100)

    assert_line(wire, conn, "look")
    refute_received {:session_frame, ^conn, {:mtts, _}}
    assert Process.alive?(conn)
  end
end
