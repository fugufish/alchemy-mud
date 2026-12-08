defmodule AlchemyMxp.NegotiationTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.{Connection, TestPipeline}
  alias AlchemyMxp.{Handler, TestWire}
  alias AlchemyTelnet.QMethod

  test "S2 init offers WILL 91 and parks :us at wantyes" do
    assert {:ok, state, [{:will, 91}]} = Handler.init([])
    assert QMethod.state(TestWire.q_state(state), :us, 91) == {:wantyes, :empty}
    assert QMethod.state(TestWire.q_state(state), :him, 91) == {:no, :empty}
  end

  test "S2 negotiate returns the T9 four-tuple for a confirming DO" do
    state = wantyes()

    assert {:ok, state, [{:subnegotiation, 91, <<>>}], [{:mxp, :active}]} =
             Handler.negotiate({:do, 91}, state)

    assert QMethod.state(TestWire.q_state(state), :us, 91) == {:yes, :empty}
    assert TestWire.wire_outs([{:subnegotiation, 91, <<>>}]) == TestWire.start_bytes()
  end

  test "S2 an unsolicited WILL 91 is refused with DONT and no state frame" do
    state = wantyes()

    assert {:ok, state, [{:dont, 91}], []} = Handler.negotiate({:will, 91}, state)
    assert QMethod.state(TestWire.q_state(state), :him, 91) == {:no, :empty}
    assert QMethod.state(TestWire.q_state(state), :us, 91) == {:wantyes, :empty}

    assert {:ok, state, [{:dont, 91}], []} = Handler.negotiate({:will, 91}, state)
    assert {:ok, _state, [], []} = Handler.negotiate({:wont, 91}, state)
  end

  test "S2 DONT refuses the offer with one inactive frame and repeats are silent" do
    state = wantyes()

    assert {:ok, state, [], [{:mxp, :inactive}]} = Handler.negotiate({:dont, 91}, state)
    assert QMethod.state(TestWire.q_state(state), :us, 91) == {:no, :empty}
    assert {:ok, _state, [], []} = Handler.negotiate({:dont, 91}, state)
    assert {:ok, _state, [], []} = Handler.negotiate({:wont, 91}, state)
  end

  test "S2 disable from yes emits WONT and one inactive frame" do
    state = yes()

    assert {:ok, state, [{:wont, 91}], [{:mxp, :inactive}]} =
             Handler.negotiate({:dont, 91}, state)

    assert QMethod.state(TestWire.q_state(state), :us, 91) == {:no, :empty}
    assert {:ok, _state, [], []} = Handler.negotiate({:dont, 91}, state)
  end

  test "S2 a settled DO repeat is silent and does not restart MXP" do
    state = yes()
    assert {:ok, state, [], []} = Handler.negotiate({:do, 91}, state)
    assert QMethod.state(TestWire.q_state(state), :us, 91) == {:yes, :empty}
  end

  test "S2 timeout of the pending offer emits inactive and clears :us" do
    state = wantyes()

    assert {:ok, state, [], [{:mxp, :inactive}]} = Handler.negotiate({:timeout, 91}, state)
    assert QMethod.state(TestWire.q_state(state), :us, 91) == {:no, :empty}
    assert {:ok, _state, [], []} = Handler.negotiate({:timeout, 91}, state)
  end

  test "S2 client DO after disable re-enables on the same connection" do
    state = disabled()

    assert {:ok, state, outs, [{:mxp, :active}]} = Handler.negotiate({:do, 91}, state)
    assert outs == [{:will, 91}, {:subnegotiation, 91, <<>>}]
    assert TestWire.wire_outs(outs) == TestWire.reenable()
    assert QMethod.state(TestWire.q_state(state), :us, 91) == {:yes, :empty}
  end

  test "S2 request_offer only re-arms WILL and is not the re-enable path" do
    assert {:ok, state, [{:will, 91}]} = Handler.request_offer(disabled())
    assert QMethod.state(TestWire.q_state(state), :us, 91) == {:wantyes, :empty}

    assert {:ok, refused, [], [{:mxp, :inactive}]} = Handler.negotiate({:dont, 91}, state)

    assert {:ok, reenabled, outs, [{:mxp, :active}]} =
             Handler.negotiate({:do, 91}, refused)

    assert TestWire.wire_outs(outs) == TestWire.reenable()
    assert QMethod.state(TestWire.q_state(reenabled), :us, 91) == {:yes, :empty}
  end

  test "S2 the pipeline offers WILL, settles DO, and stays silent on repeats" do
    wire = TestWire.open()
    conn = TestPipeline.conn_pid(wire)
    assert TestWire.take(wire) == TestWire.will()
    assert Connection.info(conn).options[91].local == :wantyes

    assert :ok = TestPipeline.send_bytes(wire, TestWire.do_bytes())
    assert TestWire.take(wire) == TestWire.start_bytes()
    assert Connection.info(conn).options[91].local == :yes
    assert_receive {:session_frame, ^conn, {:mxp, :active}}, 200

    assert :ok = TestPipeline.send_bytes(wire, TestWire.do_bytes())
    assert :ok = TestPipeline.send_bytes(wire, TestWire.do_bytes())
    assert TestWire.take(wire) == <<>>
    refute_received {:session_frame, ^conn, {:mxp, _}}
  end

  test "S2 the pipeline refuses WILL with DONT and ignores a settled WONT" do
    wire = TestWire.open()
    conn = TestPipeline.conn_pid(wire)
    assert TestWire.take(wire) == TestWire.will()

    for _ <- 1..3 do
      assert :ok = TestPipeline.send_bytes(wire, <<255, 251, 91>>)
      assert TestWire.take(wire) == <<255, 254, 91>>
    end

    assert :ok = TestPipeline.send_bytes(wire, <<255, 252, 91>>)
    assert TestWire.take(wire) == <<>>
    assert Connection.info(conn).options[91].remote == :no
    refute_received {:session_frame, ^conn, {:mxp, _}}
  end

  test "S2 the pipeline keeps a refused offer inactive and silent on repeated DONT" do
    wire = TestWire.open()
    conn = TestPipeline.conn_pid(wire)
    assert TestWire.take(wire) == TestWire.will()

    assert :ok = TestPipeline.send_bytes(wire, TestWire.dont())
    assert TestWire.take(wire) == <<>>
    assert Connection.info(conn).options[91].local == :no
    assert_receive {:session_frame, ^conn, {:mxp, :inactive}}, 200
    refute_received {:session_frame, ^conn, {:mxp, :active}}

    assert :ok = TestPipeline.send_bytes(wire, TestWire.dont())
    assert :ok = TestPipeline.send_bytes(wire, <<255, 252, 91>>)
    assert TestWire.take(wire) == <<>>
    refute_received {:session_frame, ^conn, {:mxp, _}}
  end

  test "S2 the pipeline answers an accepted disable with one WONT" do
    wire = TestWire.open()
    conn = TestPipeline.conn_pid(wire)
    assert TestWire.take(wire) == TestWire.will()
    assert :ok = TestPipeline.send_bytes(wire, TestWire.do_bytes())
    assert TestWire.take(wire) == TestWire.start_bytes()
    assert_receive {:session_frame, ^conn, {:mxp, :active}}, 200

    assert :ok = TestPipeline.send_bytes(wire, TestWire.dont())
    assert TestWire.take(wire) == TestWire.wont()
    assert Connection.info(conn).options[91].local == :no
    assert_receive {:session_frame, ^conn, {:mxp, :inactive}}, 200

    assert :ok = TestPipeline.send_bytes(wire, TestWire.dont())
    assert TestWire.take(wire) == <<>>
    refute_received {:session_frame, ^conn, {:mxp, _}}
  end

  test "S2 a negotiation timeout clears the offer before a fresh client DO" do
    wire = TestWire.open([], negotiation_timeout_ms: 50)
    conn = TestPipeline.conn_pid(wire)
    assert TestWire.take(wire) == TestWire.will()
    assert_receive {:session_frame, ^conn, {:mxp, :inactive}}, 1_000
    assert Connection.info(conn).options[91].local == :no
    refute_received {:session_frame, ^conn, {:mxp, :active}}

    assert :ok = TestPipeline.send_bytes(wire, TestWire.do_bytes())
    assert TestWire.take(wire) == TestWire.reenable()
    assert Connection.info(conn).options[91].local == :yes
    assert_receive {:session_frame, ^conn, {:mxp, :active}}, 200
  end

  defp wantyes, do: TestWire.init_state()

  defp yes, do: TestWire.negotiate_state({:do, 91}, wantyes())

  defp disabled, do: TestWire.negotiate_state({:dont, 91}, wantyes())
end
