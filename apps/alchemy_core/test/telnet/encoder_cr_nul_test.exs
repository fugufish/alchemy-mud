defmodule AlchemyCore.Telnet.EncoderCrNulTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.{Connection, TestPipeline}

  test "text pushed through a connection encodes bare CR as CR NUL" do
    wire =
      TestPipeline.open(:test_transport,
        session: {AlchemyCore.TestSession, notify: self()}
      )

    conn = TestPipeline.conn_pid(wire)
    assert :ok = Connection.push(conn, {:text, "x\ry\n"})
    assert {:ok, "x\r\0y\r\n"} = TestPipeline.recv(wire)
    TestPipeline.close(wire)
  end
end
