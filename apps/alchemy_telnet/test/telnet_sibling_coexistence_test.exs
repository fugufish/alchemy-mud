defmodule AlchemyTelnet.SiblingCoexistenceTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.{Connection, TestPipeline}
  @handler Module.concat([AlchemyTelnet, Handler])

  test "S6 sibling owns its negotiation and subnegotiation traffic" do
    wire =
      TestPipeline.open(:test_transport,
        handlers: [{@handler, notify: self()}, {AlchemyTelnet.TestSibling, notify: self()}],
        session: {AlchemyCore.TestSession, notify: self()}
      )

    conn = TestPipeline.conn_pid(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 201>>)
    assert {:ok, <<255, 251, 201>>} = TestPipeline.recv(wire)
    assert_receive {:sibling, :negotiated, {:do, 201}}
    assert :ok = TestPipeline.send_bytes(wire, <<255, 250, 201, "a", 255, 255, "b", 255, 240>>)
    assert_receive {:sibling, :decoded, {:subnegotiation, 201, <<"a", 255, "b">>}}
    assert_receive {:session_frame, ^conn, {:sibling_sb, <<"a", 255, "b">>}}
    refute_received {:alchemy_telnet, _, _, _}
    options = Connection.info(conn).options
    refute Map.has_key?(options, 0)
    refute Map.has_key?(options, 3)
    refute Map.has_key?(options, 6)
  end
end
