defmodule AlchemyNaws.MalformedSubnegotiationTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.TestPipeline
  alias AlchemyNaws.TestWire

  test "S5 malformed bodies and aborted SB do not corrupt later traffic" do
    wire = TestWire.open([{AlchemyCore.TestProtocol.Line, notify: self()}])
    conn = TestPipeline.conn_pid(wire)
    TestWire.enable(wire)

    for body <- [<<>>, <<0, 80>>, <<0, 80, 0>>, <<0, 80, 0, 24, 0>>, <<255, 255, 255, 255>>] do
      assert :ok = TestWire.send_sb(wire, body)
      refute_receive {:session_frame, ^conn, {:naws, _}}, 50
      assert Process.alive?(conn)
    end

    assert :ok = TestPipeline.send_bytes(wire, [<<255, 250, 31, 0, 80, 0, 24, 255, 241>>])
    refute_receive {:session_frame, ^conn, {:naws, _}}, 50
    assert Process.alive?(conn)
    assert :ok = TestWire.send_sb(wire, <<0, 80, 0, 24>>)
    assert :ok = TestPipeline.send_bytes(wire, "ping\r\n")
    assert_receive {:session_frame, ^conn, {:naws, %{width: 80, height: 24}}}
    assert_receive {:session_frame, ^conn, {:test_line, "ping"}}
  end
end
