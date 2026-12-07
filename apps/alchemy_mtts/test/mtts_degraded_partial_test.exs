defmodule AlchemyMtts.DegradedPartialTest do
  use ExUnit.Case, async: true
  import AlchemyMtts.Wire
  alias AlchemyCore.TestPipeline

  test "S9a a quiet cycle reports on the next event without stealing it" do
    {wire, conn} =
      open(
        handlers: [
          {handler(), quiet_ms: 100, notify: self()},
          {AlchemyCore.TestProtocol.Line, notify: nil}
        ]
      )

    start_cycle(wire, ["Mudlet"])
    Process.sleep(250)
    assert :ok = TestPipeline.send_bytes(wire, "look\r\n")

    assert {:mtts, result} = next_frame(conn)
    assert result.client_name == "Mudlet"
    assert result.terminal_type == nil
    assert result.flags == %{}
    assert result.raw == ["Mudlet"]
    assert next_frame(conn) == {:test_line, "look"}
    assert_receive {:alchemy_mtts, :closed, :quiet, ^result}

    assert :ok = TestPipeline.send_bytes(wire, is("xterm"))
    assert_silent(wire, 100)
    refute_received {:session_frame, ^conn, {:mtts, _}}
  end

  test "S9b an unanswered offer reports on the negotiation timeout" do
    {wire, conn} = open(handlers: [{handler(), notify: self()}], negotiation_timeout_ms: 100)

    assert_receive {:session_frame, ^conn, {:mtts, result}}, 500

    assert result == %{
             client_name: nil,
             terminal_type: nil,
             flags: %{},
             bitvector: nil,
             raw: []
           }

    assert_receive {:alchemy_mtts, :closed, :timeout, ^result}

    step(wire, will24(), do24())
    assert_silent(wire, 300)
    refute_received {:session_frame, ^conn, {:mtts, _}}
  end

  test "S9c a silent cycle is flushed to the session before the idle stop" do
    {wire, conn} = open(handlers: [{handler(), notify: self()}], idle_timeout_ms: 300)
    ref = Process.monitor(conn)

    start_cycle(wire, ["Mudlet"])

    receive do
      {:session_frame, ^conn, {:mtts, result}} ->
        assert result.client_name == "Mudlet"
        assert result.raw == ["Mudlet"]
        assert_receive {:DOWN, ^ref, :process, ^conn, :normal}, 1_000
        assert_received {:alchemy_mtts, :closed, :idle, ^result}

      {:DOWN, ^ref, :process, ^conn, reason} ->
        flunk("connection stopped (#{inspect(reason)}) before the MTTS frame arrived")
    after
      1_500 -> flunk("no MTTS frame and no idle stop")
    end
  end
end
