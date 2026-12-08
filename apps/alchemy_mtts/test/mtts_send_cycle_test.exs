defmodule AlchemyMtts.SendCycleTest do
  use ExUnit.Case, async: true
  import AlchemyMtts.Wire
  alias AlchemyCore.Connection

  test "S3 SEND follows WILL 24 and the frames of earlier bytes" do
    {wire, _conn} =
      open(
        handlers: [{handler(), notify: self()}, {AlchemyCore.TestProtocol.Line, notify: nil}],
        session: AlchemyCore.TestEchoSession
      )

    step(wire, "hello\r\n" <> will24(), "<<hello>>\r\n" <> send24())
    assert_silent(wire, 200)
    assert_receive {:alchemy_mtts, :negotiated, {:will, 24}, {:yes, :empty}}
  end

  test "S4 WONT 24 draws no SEND and nothing else" do
    {wire, conn} = open(handlers: [{handler(), notify: self()}])
    assert :ok = AlchemyCore.TestPipeline.send_bytes(wire, wont24())
    assert_silent(wire, 300)
    assert Connection.info(conn).options[24].remote == :no
  end
end
