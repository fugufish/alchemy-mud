defmodule AlchemyCharset.RejectedTest do
  use ExUnit.Case, async: true

  alias AlchemyCharset.Wire
  alias AlchemyCore.TestPipeline

  @handler Module.concat([AlchemyCharset, Handler])

  test "S5 REJECTED publishes no agreed name and a later line still arrives" do
    wire =
      TestPipeline.open(:test_transport,
        handlers: [
          {@handler, notify: self()},
          {AlchemyCore.TestProtocol.Line, notify: self()}
        ],
        session: {AlchemyCore.TestSession, notify: self()}
      )
      |> Wire.drain_offer()

    conn = TestPipeline.conn_pid(wire)
    assert :ok = TestPipeline.send_bytes(wire, Wire.do42())
    Wire.assert_recv(wire, Wire.request())

    assert :ok = TestPipeline.send_bytes(wire, Wire.rejected())
    assert_receive {:session_frame, ^conn, frame}
    assert frame == {:charset, %{status: :rejected, name: nil}}
    Wire.assert_silent(wire)

    assert :ok = TestPipeline.send_bytes(wire, Wire.rejected())
    refute_received {:session_frame, ^conn, {:charset, _}}
    Wire.assert_silent(wire)

    assert :ok = TestPipeline.send_bytes(wire, Wire.sb(<<2, "UTF-8">>))
    refute_received {:session_frame, ^conn, {:charset, _}}
    Wire.assert_silent(wire)

    assert :ok = TestPipeline.send_bytes(wire, "ping\r\n")
    assert_receive {:session_frame, ^conn, {:test_line, "ping"}}
  end
end
