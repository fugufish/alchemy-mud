defmodule AlchemyMxp.StartTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.TestPipeline
  alias AlchemyMxp.{Handler, TestWire}
  alias AlchemyTelnet.QMethod

  test "S3 the transition to yes emits exactly one empty option-91 start" do
    state = wantyes()

    assert {:ok, state, [{:subnegotiation, 91, <<>>}], [{:mxp, :active}]} =
             Handler.negotiate({:do, 91}, state)

    assert TestWire.wire_outs([{:subnegotiation, 91, <<>>}]) == <<255, 250, 91, 255, 240>>
    assert {:ok, _state, [], []} = Handler.negotiate({:do, 91}, state)
  end

  test "S3 a client DO from :no emits WILL 91 and then the start subnegotiation" do
    state = %{q: QMethod.new()}

    assert {:ok, state, outs, [{:mxp, :active}]} = Handler.negotiate({:do, 91}, state)
    assert outs == [{:will, 91}, {:subnegotiation, 91, <<>>}]
    assert TestWire.wire_outs(outs) == <<255, 251, 91, 255, 250, 91, 255, 240>>
    assert {:ok, _state, [], []} = Handler.negotiate({:do, 91}, state)
  end

  test "S3 decode consumes an option-91 subnegotiation and returns no frame" do
    state = %{q: QMethod.new()}
    assert {:frames, [], ^state} = Handler.decode({:subnegotiation, 91, <<>>}, state)
    assert {:frames, [], ^state} = Handler.decode({:subnegotiation, 91, "MXP ?"}, state)
    assert {:pass, ^state} = Handler.decode({:line, "hi"}, state)
    assert {:pass, ^state} = Handler.decode({:command, 239}, state)
    assert {:pass, ^state} = Handler.decode({:subnegotiation, 201, "a"}, state)
  end

  test "S3 the pipeline emits one start on enable and none on a settled repeat" do
    wire = TestWire.open()
    conn = TestPipeline.conn_pid(wire)
    assert TestWire.take(wire) == TestWire.will()

    assert :ok = TestPipeline.send_bytes(wire, TestWire.do_bytes())
    assert TestWire.take(wire) == <<255, 250, 91, 255, 240>>
    assert_receive {:session_frame, ^conn, {:mxp, :active}}, 200

    assert :ok = TestPipeline.send_bytes(wire, TestWire.do_bytes())
    assert :ok = TestPipeline.send_bytes(wire, TestWire.do_bytes())
    assert TestWire.take(wire) == <<>>
    refute_received {:session_frame, ^conn, _}
  end

  test "S3 disable then client DO emits WILL and one new start on the same connection" do
    wire = TestWire.open()
    conn = TestPipeline.conn_pid(wire)
    assert TestWire.take(wire) == TestWire.will()
    assert :ok = TestPipeline.send_bytes(wire, TestWire.do_bytes())
    assert TestWire.take(wire) == TestWire.start_bytes()
    assert_receive {:session_frame, ^conn, {:mxp, :active}}, 200

    assert :ok = TestPipeline.send_bytes(wire, TestWire.dont())
    assert TestWire.take(wire) == TestWire.wont()
    assert_receive {:session_frame, ^conn, {:mxp, :inactive}}, 200

    assert :ok = TestPipeline.send_bytes(wire, TestWire.do_bytes())
    assert TestWire.take(wire) == <<255, 251, 91, 255, 250, 91, 255, 240>>
    assert_receive {:session_frame, ^conn, {:mxp, :active}}, 200

    assert :ok = TestPipeline.send_bytes(wire, TestWire.do_bytes())
    assert TestWire.take(wire) == <<>>
    refute_received {:session_frame, ^conn, {:mxp, _}}
  end

  test "S3 a refused offer emits no start, and the later enable emits one" do
    wire = TestWire.open()
    conn = TestPipeline.conn_pid(wire)
    assert TestWire.take(wire) == TestWire.will()
    assert :ok = TestPipeline.send_bytes(wire, TestWire.dont())
    assert TestWire.take(wire) == <<>>
    assert_receive {:session_frame, ^conn, {:mxp, :inactive}}, 200

    assert :ok = TestPipeline.send_bytes(wire, TestWire.do_bytes())
    assert TestWire.take(wire) == <<255, 251, 91, 255, 250, 91, 255, 240>>
    assert_receive {:session_frame, ^conn, {:mxp, :active}}, 200
  end

  defp wantyes do
    {q, [{:will, 91}]} = QMethod.request(QMethod.new(), :us, 91, :enable)
    %{q: q}
  end
end
