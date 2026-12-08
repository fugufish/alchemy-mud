defmodule AlchemyCharset.TtableTest do
  use ExUnit.Case, async: true

  alias AlchemyCharset.Wire
  alias AlchemyCore.TestPipeline

  @handler Module.concat([AlchemyCharset, Handler])

  test "S6 TTABLE-IS is rejected and ends an outstanding REQUEST" do
    {wire, conn} = outstanding()
    assert :ok = TestPipeline.send_bytes(wire, Wire.sb(<<4, 1>>))
    assert_receive {:session_frame, ^conn, {:charset, %{status: :rejected, name: nil}}}
    Wire.assert_recv(wire, Wire.ttable_rejected())

    assert :ok = TestPipeline.send_bytes(wire, Wire.sb(<<2, "UTF-8">>))
    refute_received {:session_frame, ^conn, {:charset, _}}
    Wire.assert_silent(wire)
  end

  test "S6 TTABLE-ACK leaves the REQUEST open" do
    assert_tolerated(<<6>>)
  end

  test "S6 TTABLE-NAK leaves the REQUEST open" do
    assert_tolerated(<<7>>)
  end

  test "S6 inbound TTABLE-REJECTED leaves the REQUEST open" do
    assert_tolerated(<<5>>)
  end

  test "S6 a leading TTABLE marker still selects UTF-8" do
    {wire, conn} = outstanding()
    assert :ok = TestPipeline.send_bytes(wire, Wire.rejected())
    assert_receive {:session_frame, ^conn, {:charset, %{status: :rejected, name: nil}}}
    Wire.assert_silent(wire)

    assert :ok = TestPipeline.send_bytes(wire, Wire.sb(<<1, "[ttable ]", 1, 32, "UTF-8">>))
    Wire.assert_recv(wire, Wire.accepted("UTF-8"))
    assert_receive {:session_frame, ^conn, {:charset, %{status: :agreed, name: "UTF-8"}}}
    Wire.assert_silent(wire)
  end

  defp assert_tolerated(command) do
    {wire, conn} = outstanding()
    assert :ok = TestPipeline.send_bytes(wire, Wire.sb(command))
    refute_received {:session_frame, ^conn, {:charset, _}}
    Wire.assert_silent(wire)

    assert :ok = TestPipeline.send_bytes(wire, Wire.sb(<<2, "UTF-8">>))
    assert_receive {:session_frame, ^conn, {:charset, %{status: :agreed, name: "UTF-8"}}}
    Wire.assert_silent(wire)

    assert :ok = TestPipeline.send_bytes(wire, "ping\r\n")
    assert_receive {:session_frame, ^conn, {:test_line, "ping"}}
  end

  defp outstanding do
    wire =
      TestPipeline.open(:test_transport,
        handlers: [
          {@handler, notify: self()},
          {AlchemyCore.TestProtocol.Line, notify: self()}
        ],
        session: {AlchemyCore.TestSession, notify: self()}
      )
      |> Wire.drain_offer()

    assert :ok = TestPipeline.send_bytes(wire, Wire.do42())
    Wire.assert_recv(wire, Wire.request())
    assert :ok = TestPipeline.send_bytes(wire, Wire.will42())
    Wire.assert_silent(wire)
    {wire, TestPipeline.conn_pid(wire)}
  end
end
