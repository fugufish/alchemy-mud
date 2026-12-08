defmodule AlchemyMtts.CrossedOfferTest do
  use ExUnit.Case, async: true
  import AlchemyMtts.Wire
  alias AlchemyCore.{Connection, TestPipeline}

  test "S13 a crossed WILL 24 settles once, through QMethod, and the cycle still runs" do
    {wire, conn} = open_raw(handlers: [{handler(), notify: self()}])

    assert :ok = TestPipeline.send_bytes(wire, will24() <> will24())
    recv_exactly(wire, do24() <> send24(), 500)
    assert_silent(wire, 300)

    assert_receive {:alchemy_mtts, :negotiated, {:will, 24}, {:yes, :empty}}
    refute_received {:alchemy_mtts, :negotiated, {:will, 24}, _}
    assert Connection.info(conn).options[24].remote == :yes

    Enum.each(["Mudlet", "xterm", "MTTS 13"], &step(wire, is(&1), send24()))
    assert :ok = TestPipeline.send_bytes(wire, is("MTTS 13"))
    assert {:mtts, %{raw: ["Mudlet", "xterm", "MTTS 13"]}} = next_frame(conn)

    {:ok, {_, [imports: imports]}} = :beam_lib.chunks(:code.which(handler()), [:imports])
    assert {AlchemyTelnet.QMethod, :inbound, 3} in imports
    assert {AlchemyTelnet.QMethod, :request, 4} in imports
  end
end
