defmodule AlchemyEor.NegotiationTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.{Connection, TestPipeline}
  alias AlchemyCore.Connection.Negotiation
  alias AlchemyTelnet.QMethod
  @handler Module.concat([AlchemyEor, Handler])

  defp open(opts \\ []) do
    TestPipeline.open(:test_transport, handlers: [{@handler, Keyword.put(opts, :notify, self())}])
  end

  defp silent(wire), do: assert({:timeout, _} = catch_exit(TestPipeline.recv(wire, 200)))

  test "S2 default offer settles on DO and duplicate DO is silent" do
    {shadow, [{:will, 25}]} = QMethod.request(QMethod.new(), :us, 25, :enable)
    wire = open()
    conn = TestPipeline.conn_pid(wire)
    assert {:ok, <<255, 251, 25>>} = TestPipeline.recv(wire)
    assert Connection.info(conn).options[25].local == :wantyes
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 25>>)
    {shadow, []} = QMethod.inbound(shadow, {:do, 25}, true)
    silent(wire)
    assert Connection.info(conn).options[25].local == :yes
    assert_receive {:alchemy_eor, :negotiated, {:do, 25}, state}, 1_000
    assert state == QMethod.state(shadow, :us, 25)
    assert state == {:yes, :empty}
    for _ <- 1..2, do: assert(:ok = TestPipeline.send_bytes(wire, <<255, 253, 25>>))
    silent(wire)
    refute_received {:alchemy_eor, _, _, _}
  end

  test "S2 peer DO can start an offer when configured offer false" do
    wire = open(offer: false)
    conn = TestPipeline.conn_pid(wire)
    silent(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 25>>)
    assert {:ok, <<255, 251, 25>>} = TestPipeline.recv(wire)
    {shadow, [{:will, 25}]} = QMethod.inbound(QMethod.new(), {:do, 25}, true)
    assert_receive {:alchemy_eor, :negotiated, {:do, 25}, state}, 1_000
    assert state == QMethod.state(shadow, :us, 25)
    assert state == {:yes, :empty}
    assert Connection.info(conn).options[25].local == :yes
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 25>>)
    silent(wire)
    refute_received {:alchemy_eor, _, _, _}
  end

  test "S3 pending refusal and repeated DONT are silent" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)
    assert {:ok, <<255, 251, 25>>} = TestPipeline.recv(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 25>>)
    silent(wire)
    assert Connection.info(conn).options[25].local == :no
    assert_receive {:alchemy_eor, :negotiated, {:dont, 25}, {:no, :empty}}, 1_000
    assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 25>>)
    silent(wire)
  end

  test "S3 accepted disable and unsolicited WILL settle without a loop" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)
    assert {:ok, <<255, 251, 25>>} = TestPipeline.recv(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 25>>)
    silent(wire)
    assert Connection.info(conn).options[25].local == :yes
    assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 25>>)
    assert {:ok, <<255, 252, 25>>} = TestPipeline.recv(wire)
    assert Connection.info(conn).options[25].local == :no
    assert_receive {:alchemy_eor, :negotiated, {:dont, 25}, {:no, :empty}}, 1_000
    assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 25>>)
    silent(wire)

    for _ <- 1..3 do
      assert :ok = TestPipeline.send_bytes(wire, <<255, 251, 25>>)
      assert {:ok, <<255, 254, 25>>} = TestPipeline.recv(wire)
    end

    assert :ok = TestPipeline.send_bytes(wire, <<255, 252, 25>>)
    silent(wire)
  end

  test "S3 timeout clears helper state before a fresh peer request" do
    wire =
      TestPipeline.open(:test_transport,
        handlers: [{@handler, notify: self()}],
        negotiation_timeout_ms: 50
      )

    conn = TestPipeline.conn_pid(wire)
    assert {:ok, <<255, 251, 25>>} = TestPipeline.recv(wire)
    assert_receive {:alchemy_eor, :negotiated, {:timeout, 25}, {:no, :empty}}, 1_000
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 25>>)
    assert {:ok, <<255, 251, 25>>} = TestPipeline.recv(wire)
    assert :ok = Connection.push(conn, {:prompt, "a"})
    assert {:ok, <<"a", 255, 239>>} = TestPipeline.recv(wire)
  end

  test "S3 explicit request_offer emits a new WILL after refusal" do
    {shadow, [{:will, 25}]} = QMethod.request(QMethod.new(), :us, 25, :enable)
    {:ok, state, outs} = apply(@handler, :init, [[offer: true]])
    neg = Negotiation.new([{@handler, state}], 60_000)
    {neg, [{:send, offer}]} = Negotiation.emit(neg, outs)
    assert IO.iodata_to_binary(offer) == <<255, 251, 25>>
    {neg, handlers, []} = Negotiation.inbound(neg, [{@handler, state}], {:dont, 25})
    {shadow, []} = QMethod.inbound(shadow, {:dont, 25}, true)
    assert Negotiation.options(neg)[25].local == :no
    [{@handler, state}] = handlers
    {shadow, [{:will, 25}]} = QMethod.request(shadow, :us, 25, :enable)
    {:ok, state, outs} = apply(@handler, :request_offer, [state])
    {neg, [{:send, offer}]} = Negotiation.emit(neg, outs)
    assert IO.iodata_to_binary(offer) == <<255, 251, 25>>
    {neg, [{@handler, _state}], []} = Negotiation.inbound(neg, [{@handler, state}], {:do, 25})
    {shadow, []} = QMethod.inbound(shadow, {:do, 25}, true)
    assert Negotiation.options(neg)[25].local == :yes
    assert QMethod.state(shadow, :us, 25) == {:yes, :empty}
  end
end
