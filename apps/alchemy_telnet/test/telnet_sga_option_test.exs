defmodule AlchemyTelnet.SgaOptionTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.{Connection, TestPipeline}
  @handler Module.concat([AlchemyTelnet, Handler])

  test "S3 DO 3 gets one WILL 3 and settles" do
    wire =
      TestPipeline.open(:test_transport,
        handlers: [{@handler, notify: self()}],
        session: {AlchemyCore.TestSession, notify: self()}
      )

    conn = TestPipeline.conn_pid(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 3>>)
    assert {:ok, <<255, 251, 3>>} = TestPipeline.recv(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 3>>)
    assert {:timeout, _} = catch_exit(TestPipeline.recv(wire, 200))
    assert Connection.info(conn).options[3].local == :yes
  end
end
