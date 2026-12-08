defmodule AlchemyMtts.SiblingCoexistenceTest do
  use ExUnit.Case, async: true
  import AlchemyMtts.Wire
  alias AlchemyCore.{Connection, TestPipeline}
  alias AlchemyMtts.TestSibling

  @do201 <<255, 253, 201>>
  @will201 <<255, 251, 201>>

  test "S12a interleaved sibling traffic is untouched by the MTTS cycle" do
    # Default quiet window here: this case interleaves several round trips and
    # must not close on :quiet under load. S12b covers the short window.
    {wire, conn} =
      open(handlers: [{handler(), notify: self()}, {TestSibling, notify: self()}])

    step(wire, will24(), send24())
    step(wire, @do201, @will201)
    assert_receive {:sibling, :negotiated, {:do, 201}}
    step(wire, is("Mudlet"), send24())

    assert :ok =
             TestPipeline.send_bytes(wire, <<255, 250, 201, "a", 255, 255, "b", 255, 240>>)

    assert_receive {:sibling, :decoded, {:subnegotiation, 201, <<"a", 255, "b">>}}
    assert next_frame(conn) == {:sibling_sb, <<"a", 255, "b">>}

    step(wire, is("xterm"), send24())
    step(wire, is("MTTS 13"), send24())
    assert :ok = TestPipeline.send_bytes(wire, is("MTTS 13"))
    assert {:mtts, result} = next_frame(conn)
    assert result.raw == ["Mudlet", "xterm", "MTTS 13"]

    refute_received {:alchemy_mtts, :negotiated, {_, 201}, _}
    refute_received {:sibling, :negotiated, {_, 24}}
    refute_received {:sibling, :decoded, {:subnegotiation, 24, _}}

    options = Connection.info(conn).options
    assert options[201].local == :yes
    assert options[24].remote == :yes
  end

  test "S12b a quiet close rides on a sibling's chunk without taking its event" do
    {wire, conn} =
      open(handlers: [{handler(), quiet_ms: 300, notify: self()}, {TestSibling, notify: self()}])

    start_cycle(wire, ["Mudlet"])
    Process.sleep(700)

    step(wire, <<255, 250, 201, "z", 255, 240>> <> @do201, @will201)
    assert {:mtts, result} = next_frame(conn)
    assert result.raw == ["Mudlet"]
    assert next_frame(conn) == {:sibling_sb, "z"}
    assert_receive {:alchemy_mtts, :closed, :quiet, ^result}
    assert_silent(wire, 100)
    refute_received {:session_frame, ^conn, _}
  end
end
