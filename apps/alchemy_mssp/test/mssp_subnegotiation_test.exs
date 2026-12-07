defmodule AlchemyMssp.SubnegotiationTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.Connection
  alias AlchemyCore.TestPipeline
  alias AlchemyMssp.TestStatus
  alias AlchemyMssp.TestWire

  @handler Module.concat([AlchemyMssp, Handler])

  test "S3 the first DO sends one SB, a repeat DO is silent, and DONT then DO refreshes" do
    agent = TestStatus.start(3, 1_700_000_000)
    wire = TestWire.open([{@handler, TestWire.opts(agent)}])
    conn = TestPipeline.conn_pid(wire)
    assert {:ok, <<255, 251, 70>>} = TestWire.recv_exact(wire, 3)

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 70>>)
    first = TestWire.sb("3", "1700000000")
    assert {:ok, ^first} = TestWire.recv_exact(wire, byte_size(first))
    assert :ok = TestWire.refute_bytes(wire, 200)
    assert Connection.info(conn).options[70].local == :yes
    assert_receive {:alchemy_mssp, :negotiated, {:do, 70}}

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 70>>)
    assert :ok = TestWire.refute_bytes(wire, 200)
    refute_received {:alchemy_mssp, :negotiated, {:do, 70}}
    assert Connection.info(conn).options[70].local == :yes

    :ok = TestStatus.put(agent, :players, 4)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 70>>)
    assert {:ok, <<255, 252, 70>>} = TestWire.recv_exact(wire, 3)
    assert Connection.info(conn).options[70].local == :no

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 70>>)
    refreshed = <<255, 251, 70>> <> TestWire.sb("4", "1700000000")
    assert {:ok, ^refreshed} = TestWire.recv_exact(wire, byte_size(refreshed))
    assert Connection.info(conn).options[70].local == :yes
    assert :ok = TestWire.refute_bytes(wire, 200)
  end
end
