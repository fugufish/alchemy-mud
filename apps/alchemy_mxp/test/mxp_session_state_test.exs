defmodule AlchemyMxp.SessionStateTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.{Connection, TestPipeline}
  alias AlchemyMxp.{Handler, TestSession, TestWire}
  alias AlchemyTelnet.QMethod

  test "S4 negotiate frames are the fourth element and init sends none" do
    assert {:ok, _state, [{:will, 91}]} = Handler.init([])

    offered = wantyes()

    assert {:ok, offered, [{:subnegotiation, 91, <<>>}], [{:mxp, :active}]} =
             Handler.negotiate({:do, 91}, offered)

    refused = wantyes()

    assert {:ok, _refused, [], [{:mxp, :inactive}]} =
             Handler.negotiate({:dont, 91}, refused)

    assert {:ok, _timed_out, [], [{:mxp, :inactive}]} =
             Handler.negotiate({:timeout, 91}, wantyes())

    enabled = yes()

    assert {:ok, enabled, [{:wont, 91}], [{:mxp, :inactive}]} =
             Handler.negotiate({:dont, 91}, enabled)

    assert {:ok, reenabled, outs, [{:mxp, :active}]} =
             Handler.negotiate({:do, 91}, %{q: QMethod.new()})

    assert TestWire.wire_outs(outs) == TestWire.reenable()
    assert QMethod.state(reenabled.q, :us, 91) == {:yes, :empty}
    assert {:ok, _reenabled, [], []} = Handler.negotiate({:do, 91}, reenabled)
  end

  test "S4 before negotiation the session has no MXP frame and info has no MXP key" do
    wire = TestWire.open()
    conn = TestPipeline.conn_pid(wire)
    assert TestWire.take(wire) == TestWire.will()
    refute_received {:session_frame, ^conn, {:mxp, _}}
    assert info_keys(conn) == [:handlers, :options, :queued_bytes]
    refute Map.has_key?(Connection.info(conn), :mxp)
  end

  test "S4 an accepted DO delivers active after the start bytes" do
    wire = TestWire.open([], session: {TestSession, notify: self()})
    conn = TestPipeline.conn_pid(wire)
    assert TestWire.take(wire) == TestWire.will()

    assert :ok = TestPipeline.send_bytes(wire, TestWire.do_bytes())
    assert TestWire.take(wire) == TestWire.start_bytes() <> TestSession.active_bytes()
    assert_receive {:session_frame, ^conn, {:mxp, :active}}, 200
    refute_received {:session_frame, ^conn, {:mxp, :inactive}}
    assert info_keys(conn) == [:handlers, :options, :queued_bytes]
    assert Connection.info(conn).options[91].local == :yes
  end

  test "S4 the first refused offer delivers inactive and no earlier active frame" do
    wire = TestWire.open()
    conn = TestPipeline.conn_pid(wire)
    assert TestWire.take(wire) == TestWire.will()
    refute_received {:session_frame, ^conn, {:mxp, _}}

    assert :ok = TestPipeline.send_bytes(wire, TestWire.dont())
    assert TestWire.take(wire) == <<>>
    assert_receive {:session_frame, ^conn, {:mxp, :inactive}}, 200
    refute_received {:session_frame, ^conn, {:mxp, :active}}
    assert Connection.info(conn).options[91].local == :no
    refute Map.has_key?(Connection.info(conn), :mxp)
  end

  test "S4 disable delivers inactive once and a client DO delivers active again" do
    wire = TestWire.open([], session: {TestSession, notify: self()})
    conn = TestPipeline.conn_pid(wire)
    assert TestWire.take(wire) == TestWire.will()
    assert :ok = TestPipeline.send_bytes(wire, TestWire.do_bytes())
    assert TestWire.take(wire) == TestWire.start_bytes() <> TestSession.active_bytes()
    assert_receive {:session_frame, ^conn, {:mxp, :active}}, 200

    assert :ok = TestPipeline.send_bytes(wire, TestWire.dont())
    assert TestWire.take(wire) == TestWire.wont() <> TestSession.inactive_bytes()
    assert_receive {:session_frame, ^conn, {:mxp, :inactive}}, 200
    assert Connection.info(conn).options[91].local == :no

    assert :ok = TestPipeline.send_bytes(wire, TestWire.dont())
    assert TestWire.take(wire) == <<>>
    refute_received {:session_frame, ^conn, {:mxp, _}}

    assert :ok = TestPipeline.send_bytes(wire, TestWire.do_bytes())

    assert TestWire.take(wire) ==
             TestWire.reenable() <> TestSession.active_bytes()

    assert_receive {:session_frame, ^conn, {:mxp, :active}}, 200
    assert Connection.info(conn).options[91].local == :yes
    refute Map.has_key?(Connection.info(conn), :mxp)
  end

  test "S4 a timed-out offer delivers inactive without a prior active frame" do
    wire = TestWire.open([], negotiation_timeout_ms: 50)
    conn = TestPipeline.conn_pid(wire)
    assert TestWire.take(wire) == TestWire.will()
    assert_receive {:session_frame, ^conn, {:mxp, :inactive}}, 1_000
    refute_received {:session_frame, ^conn, {:mxp, :active}}
    assert Connection.info(conn).options[91].local == :no
  end

  defp info_keys(conn) do
    conn |> Connection.info() |> Map.keys() |> Enum.sort()
  end

  defp wantyes do
    {q, [{:will, 91}]} = QMethod.request(QMethod.new(), :us, 91, :enable)
    %{q: q}
  end

  defp yes do
    {q, []} = QMethod.inbound(wantyes().q, {:do, 91}, true)
    %{q: q}
  end
end
