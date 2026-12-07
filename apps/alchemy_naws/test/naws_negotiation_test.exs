defmodule AlchemyNaws.NegotiationTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.{Connection, TestPipeline}
  alias AlchemyNaws.TestWire

  test "S2 pre-enable SB is ignored and repeated WILL is silent" do
    wire = TestWire.open()
    conn = TestPipeline.conn_pid(wire)
    assert :ok = TestWire.send_sb(wire, <<0, 80, 0, 24>>)
    refute_receive {:session_frame, ^conn, {:naws, _}}, 100
    TestWire.enable(wire)
    assert Connection.info(conn).options[31].remote == :yes

    for _ <- 1..2 do
      assert :ok = TestPipeline.send_bytes(wire, <<255, 251, 31>>)
      TestWire.assert_silent(wire)
    end

    refute_received {:alchemy_naws, _, _, _}
  end

  test "S2 refusal, repeats, and later WILL" do
    wire = TestWire.open()
    conn = TestPipeline.conn_pid(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 252, 31>>)
    TestWire.assert_silent(wire)
    assert_receive {:alchemy_naws, :negotiated, {:wont, 31}, {:no, :empty}}
    assert Connection.info(conn).options[31].remote == :no

    for _ <- 1..2 do
      assert :ok = TestPipeline.send_bytes(wire, <<255, 252, 31>>)
      TestWire.assert_silent(wire)
    end

    assert :ok = TestWire.send_sb(wire, <<0, 80, 0, 24>>)
    refute_receive {:session_frame, ^conn, {:naws, _}}, 100
    assert :ok = TestPipeline.send_bytes(wire, <<255, 251, 31>>)
    assert {:ok, <<255, 253, 31>>} = TestPipeline.recv(wire)
    assert Connection.info(conn).options[31].remote == :yes
    TestWire.assert_silent(wire)
  end

  test "S2 WONT after a size disables further frames" do
    wire = TestWire.open()
    conn = TestPipeline.conn_pid(wire)
    TestWire.enable(wire)
    assert :ok = TestWire.send_sb(wire, <<0, 80, 0, 24>>)
    assert_receive {:session_frame, ^conn, {:naws, %{width: 80, height: 24}}}
    assert :ok = TestPipeline.send_bytes(wire, <<255, 252, 31>>)
    assert {:ok, <<255, 254, 31>>} = TestPipeline.recv(wire)
    TestWire.assert_silent(wire)
    assert_receive {:alchemy_naws, :negotiated, {:wont, 31}, {:no, :empty}}
    assert Connection.info(conn).options[31].remote == :no
    assert :ok = TestWire.send_sb(wire, <<0, 80, 0, 24>>)
    refute_receive {:session_frame, ^conn, {:naws, _}}, 100
  end

  test "S2 client DO is refused every time" do
    wire = TestWire.open()
    conn = TestPipeline.conn_pid(wire)

    for _ <- 1..2 do
      assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 31>>)
      assert {:ok, <<255, 252, 31>>} = TestPipeline.recv(wire)
      TestWire.assert_silent(wire)
      assert Connection.info(conn).options[31].local == :no
    end
  end
end
