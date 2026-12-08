defmodule AlchemyEcho.DefaultOffAndPipelineTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.{Connection, TestPipeline}

  @echo Module.concat([AlchemyEcho])
  @handler Module.concat([AlchemyEcho, Handler])

  test "S9 echo is off until suppress, and a line still reaches the session" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)

    assert Map.get(Connection.info(conn).options, 1, %{local: :no, remote: :no}).local == :no

    assert :ok = apply(@echo, :suppress, [conn])
    assert {:ok, <<255, 251, 1>>} = TestPipeline.recv(wire)
    assert Connection.info(conn).options[1].local == :wantyes
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 1>>)
    assert_receive {:alchemy_echo, :negotiated, {:do, 1}, {:yes, :empty}}
    assert Connection.info(conn).options[1].local == :yes

    assert :ok = TestPipeline.send_bytes(wire, "secret\r\n")
    assert_receive {:session_frame, ^conn, {:line, "secret"}}
  end

  defp open do
    TestPipeline.open(:test_transport,
      handlers: [{@handler, notify: self()}],
      session: {AlchemyCore.TestSession, notify: self()}
    )
  end
end
