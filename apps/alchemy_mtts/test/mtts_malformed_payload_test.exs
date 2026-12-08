defmodule AlchemyMtts.MalformedPayloadTest do
  use ExUnit.Case, async: true
  import AlchemyMtts.Wire
  alias AlchemyCore.TestPipeline

  defp open_mtts(overrides \\ []),
    do: open([handlers: [{handler(), notify: self()}]] ++ overrides)

  defp finish_with_repeat(wire, conn, last) do
    assert :ok = TestPipeline.send_bytes(wire, is(last))
    assert {:mtts, result} = next_frame(conn)
    assert_receive {:alchemy_mtts, :closed, :repeat, ^result}
    result
  end

  defp assert_alive(wire, conn) do
    assert_line(wire, conn, "still here")
    assert Process.alive?(conn)
  end

  test "S10a a non-numeric bitvector leaves flags empty" do
    {wire, conn} = open_mtts()
    start_cycle(wire, ["Mudlet", "xterm", "MTTS notanumber"])
    result = finish_with_repeat(wire, conn, "MTTS notanumber")
    assert result.client_name == "Mudlet"
    assert result.flags == %{}
    assert result.bitvector == nil
    assert_alive(wire, conn)
  end

  test "S10b an empty IS is captured; non-IS SB 24 bodies are ignored" do
    {wire, conn} = open_mtts()
    start_cycle(wire, [""])
    assert_receive {:alchemy_mtts, :captured, [""]}

    assert :ok = TestPipeline.send_bytes(wire, <<255, 250, 24, 255, 240>>)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 250, 24, 1, 255, 240>>)
    assert_silent(wire, 100)
    refute_received {:alchemy_mtts, :captured, _}
    refute_received {:session_frame, ^conn, {:mtts, _}}
    assert_alive(wire, conn)
  end

  test "S10c arbitrary bytes are kept raw" do
    bytes = <<0xC3, 0x28, 0xFF, 0x80>>
    {wire, conn} = open_mtts()
    start_cycle(wire, [bytes])
    assert_receive {:alchemy_mtts, :captured, [^bytes]}
    result = finish_with_repeat(wire, conn, bytes)
    assert result.raw == [bytes]
    assert result.client_name == bytes
    assert_alive(wire, conn)
  end

  test "S10d an oversized IS is truncated and the cycle still ends" do
    {wire, conn} = open_mtts(max_frame_bytes: 1_024)
    start_cycle(wire, [:binary.copy("a", 4_096)])
    assert_receive {:alchemy_mtts, :captured, [first]}
    assert byte_size(first) == 1_023
    assert first == :binary.copy("a", 1_023)

    Enum.each(["xterm", "MTTS 1"], &step(wire, is(&1), send24()))
    result = finish_with_repeat(wire, conn, "MTTS 1")
    assert result.raw == [first, "xterm", "MTTS 1"]
    assert_alive(wire, conn)
  end

  test "S10e unsolicited IS before WILL 24 and after the frame is ignored" do
    {wire, conn} = open_mtts()

    assert :ok = TestPipeline.send_bytes(wire, is("early"))
    assert_silent(wire, 100)
    refute_received {:alchemy_mtts, :captured, _}

    start_cycle(wire, ["Mudlet", "xterm", "MTTS 1"])
    result = finish_with_repeat(wire, conn, "MTTS 1")
    refute "early" in result.raw
    assert result.raw == ["Mudlet", "xterm", "MTTS 1"]

    for n <- 1..3 do
      assert_received {:alchemy_mtts, :captured, captured} when length(captured) == n
    end

    assert :ok = TestPipeline.send_bytes(wire, is("late"))
    assert_silent(wire, 100)
    refute_received {:session_frame, ^conn, {:mtts, _}}
    refute_received {:alchemy_mtts, :captured, _}
    assert_alive(wire, conn)
  end
end
