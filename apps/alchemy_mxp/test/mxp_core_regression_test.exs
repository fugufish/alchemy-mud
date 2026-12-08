defmodule AlchemyMxp.CoreRegressionTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.{Connection, TestPipeline}
  alias AlchemyMxp.{TestSibling, TestWire}

  defp open(overrides \\ []) do
    TestWire.open([{TestSibling, notify: self()}], overrides)
  end

  test "S8 split negotiation and sibling subnegotiation match the unsplit control" do
    split = open()
    control = open()
    split_conn = TestPipeline.conn_pid(split)
    control_conn = TestPipeline.conn_pid(control)
    assert TestWire.take(split) == TestWire.will()
    assert TestWire.take(control) == TestWire.will()

    bytes = <<255, 253, 91, 255, 250, 201, "a", 255, 255, "b", 255, 240>>
    for <<byte <- bytes>>, do: assert(:ok = TestPipeline.send_bytes(split, <<byte>>))
    assert :ok = TestPipeline.send_bytes(control, bytes)
    assert TestWire.take(split) == TestWire.start_bytes()
    assert TestWire.take(control) == TestWire.start_bytes()

    for conn <- [split_conn, control_conn] do
      assert Connection.info(conn).options[91].local == :yes
      assert_receive {:session_frame, ^conn, {:mxp, :active}}, 1_000

      assert_receive {:session_frame, ^conn, {:mxp_sibling_sb, <<"a", 255, "b">>}},
                     1_000
    end

    refute_received {:mxp_sibling, :saw, {:subnegotiation, 91, _}}
  end

  test "S8 escaped IAC inside a line reaches the session" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)
    assert TestWire.take(wire) == TestWire.will()
    assert :ok = TestPipeline.send_bytes(wire, <<"x", 255, 255, "y\r\n">>)
    assert_receive {:session_frame, ^conn, {:line, <<"x", 255, "y">>}}, 1_000
  end

  test "S8 oversized sibling subnegotiation truncates and the next line survives" do
    wire = open(max_frame_bytes: 1_024, oversize_policy: :truncate)
    conn = TestPipeline.conn_pid(wire)
    assert TestWire.take(wire) == TestWire.will()

    assert :ok =
             TestPipeline.send_bytes(wire, [
               <<255, 250, 201>>,
               :binary.copy("A", 4_096),
               <<255, 240>>
             ])

    assert_receive {:session_frame, ^conn, {:mxp_sibling_sb, payload}}, 1_000
    assert payload == :binary.copy("A", 1_024)
    refute_receive {:session_frame, ^conn, {:mxp_sibling_sb, _}}, 50
    assert :ok = TestPipeline.send_bytes(wire, "still here\r\n")
    assert_receive {:session_frame, ^conn, {:line, "still here"}}, 1_000
  end

  test "S8 an oversized unterminated subnegotiation disconnects without a sibling frame" do
    wire = open(max_frame_bytes: 1_024, oversize_policy: :disconnect)
    conn = TestPipeline.conn_pid(wire)
    assert TestWire.take(wire) == TestWire.will()

    assert TestPipeline.send_bytes(wire, [<<255, 250, 201>>, :binary.copy("A", 4_096)]) in [
             :ok,
             {:error, :closed}
           ]

    assert :ok = TestPipeline.await_closed(wire)
    refute_receive {:session_frame, ^conn, {:mxp_sibling_sb, _}}, 50
  end

  test "S8 every unowned positive verb is refused statelessly" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)
    assert TestWire.take(wire) == TestWire.will()

    for _ <- 1..3 do
      assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 99>>)
      assert TestWire.take(wire) == <<255, 252, 99>>
    end

    for _ <- 1..3 do
      assert :ok = TestPipeline.send_bytes(wire, <<255, 251, 99>>)
      assert TestWire.take(wire) == <<255, 254, 99>>
    end

    assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 99, 255, 252, 99>>)
    assert TestWire.take(wire) == <<>>
    assert :ok = TestPipeline.send_bytes(wire, "still here\r\n")
    assert_receive {:session_frame, ^conn, {:line, "still here"}}, 1_000
    refute Map.has_key?(Connection.info(conn).options, 99)
  end
end
