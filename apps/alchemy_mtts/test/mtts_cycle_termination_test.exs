defmodule AlchemyMtts.CycleTerminationTest do
  use ExUnit.Case, async: true
  import AlchemyMtts.Wire
  alias AlchemyCore.TestPipeline

  test "S6a a repeated IS ends the cycle after 4 SENDs" do
    {wire, _conn} = open(handlers: [{handler(), notify: self()}])

    # WILL 24 draws SEND 1; each of the three distinct IS draws SENDs 2-4.
    start_cycle(wire, ["Mudlet", "XTERM-256COLOR", "MTTS 13"])
    assert :ok = TestPipeline.send_bytes(wire, is("MTTS 13"))
    assert_silent(wire, 300)

    assert_receive {:alchemy_mtts, :closed, :repeat,
                    %{raw: ["Mudlet", "XTERM-256COLOR", "MTTS 13"]}}
  end

  test "S6b a never-repeating client is cut off after max_sends SENDs" do
    max = max_sends()
    {wire, _conn} = open(handlers: [{handler(), notify: self()}])

    step(wire, will24(), send24())

    for i <- 1..(max - 1)//1 do
      step(wire, is("v#{i}"), send24())
    end

    assert :ok = TestPipeline.send_bytes(wire, is("v#{max}"))
    assert_silent(wire, 300)
    extra = "v#{max + 1}"
    assert :ok = TestPipeline.send_bytes(wire, is(extra))
    assert_silent(wire, 300)

    assert_receive {:alchemy_mtts, :closed, :bound, %{raw: raw}}
    assert length(raw) == max
    assert raw == Enum.map(1..max, &"v#{&1}")
    refute extra in raw
  end
end
