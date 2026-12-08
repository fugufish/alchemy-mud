defmodule AlchemyMssp.MalformedInputTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.Connection
  alias AlchemyCore.TestPipeline
  alias AlchemyMssp.TestStatus
  alias AlchemyMssp.TestWire

  @handler Module.concat([AlchemyMssp, Handler])

  test "S11 a stray inbound SB 70 is ignored and the next line still frames" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)
    assert {:ok, <<255, 251, 70>>} = TestWire.recv_exact(wire, 3)

    stray = <<255, 250, 70, 1, "X", 2, "Y", 0, 255, 255, 255, 240, "after\r\n">>
    assert :ok = TestPipeline.send_bytes(wire, stray)
    assert_receive {:session_frame, ^conn, {:test_line, "after"}}
    assert Process.alive?(conn)
    assert :ok = TestWire.refute_bytes(wire, 200)
  end

  test "S11 DO after DONT sends a fresh SB and the next line still frames" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)
    assert {:ok, <<255, 251, 70>>} = TestWire.recv_exact(wire, 3)

    assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 70>>)
    assert :ok = TestWire.refute_bytes(wire, 200)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 70>>)
    expected = <<255, 251, 70>> <> TestWire.sb("3", "1700000000")
    assert {:ok, ^expected} = TestWire.recv_exact(wire, byte_size(expected))
    assert Connection.info(conn).options[70].local == :yes

    assert :ok = TestPipeline.send_bytes(wire, "next\r\n")
    assert_receive {:session_frame, ^conn, {:test_line, "next"}}
    assert Process.alive?(conn)
  end

  test "S11 a raising status source still sends an SB and leaves the connection alive" do
    agent = TestStatus.start(3, 1_700_000_000)
    wire = TestWire.open([{@handler, TestWire.opts(agent)}, AlchemyCore.TestProtocol.Line])
    conn = TestPipeline.conn_pid(wire)
    assert {:ok, <<255, 251, 70>>} = TestWire.recv_exact(wire, 3)

    :ok = TestStatus.put(agent, :players, :raise)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 70>>)
    assert {:ok, frame} = TestWire.recv_until(wire, <<255, 240>>)

    assert {"PLAYERS", [players]} =
             List.keyfind(TestWire.parse(TestWire.sb_body(frame)), "PLAYERS", 0)

    assert players =~ ~r/^\d+$/
    assert Process.alive?(conn)
  end

  defp open do
    opts = TestWire.opts(TestStatus.start(3, 1_700_000_000))
    TestWire.open([{@handler, opts}, AlchemyCore.TestProtocol.Line])
  end
end
