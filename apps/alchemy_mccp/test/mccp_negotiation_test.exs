defmodule AlchemyMccp.NegotiationTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.{Connection, TestPipeline}
  alias AlchemyTelnet.QMethod
  @handler Module.concat([AlchemyMccp, Handler])

  @will <<255, 251, 86>>
  @wont <<255, 252, 86>>
  @do_ <<255, 253, 86>>
  @dont <<255, 254, 86>>
  @will_remote <<255, 251, 86>>
  @wont_remote <<255, 252, 86>>
  @marker <<255, 250, 86, 255, 240>>

  defp open(opts \\ []) do
    TestPipeline.open(:test_transport,
      handlers: [{@handler, Keyword.put(opts, :notify, self())}],
      session: {AlchemyCore.TestSession, notify: self()}
    )
  end

  defp silent(wire), do: AlchemyMccp.TestSilence.assert_no_output(wire)

  test "S2 default offer: DO accepts with only the marker, duplicate DO is silent, DONT finishes then WONT" do
    {shadow, [{:will, 86}]} = QMethod.request(QMethod.new(), :us, 86, :enable)
    wire = open()
    conn = TestPipeline.conn_pid(wire)
    assert {:ok, @will} = TestPipeline.recv(wire)
    assert Connection.info(conn).options[86].local == :wantyes

    assert :ok = TestPipeline.send_bytes(wire, @do_)
    {shadow, []} = QMethod.inbound(shadow, {:do, 86}, true)
    assert {:ok, @marker} = TestPipeline.recv(wire)
    assert_receive {:alchemy_mccp, :negotiated, {:do, 86}, state}, 1_000
    assert state == QMethod.state(shadow, :us, 86)
    assert state == {:yes, :empty}
    assert Connection.info(conn).options[86].local == :yes

    for _ <- 1..2, do: assert(:ok = TestPipeline.send_bytes(wire, @do_))
    silent(wire)
    refute_received {:alchemy_mccp, _, _, _}
    assert Connection.info(conn).options[86].local == :yes

    assert :ok = TestPipeline.send_bytes(wire, @dont)
    {shadow, [{:wont, 86}]} = QMethod.inbound(shadow, {:dont, 86}, true)
    assert {:ok, trailer} = TestPipeline.recv(wire)
    assert trailer == empty_stream_trailer()
    assert {:ok, @wont} = TestPipeline.recv(wire)
    assert Connection.info(conn).options[86].local == :no
    assert_receive {:alchemy_mccp, :negotiated, {:dont, 86}, state}, 1_000
    assert state == QMethod.state(shadow, :us, 86)
    assert state == {:no, :empty}

    assert :ok = TestPipeline.send_bytes(wire, @dont)
    silent(wire)
    assert Connection.info(conn).options[86].local == :no
  end

  test "S2 offer false: peer DO gets WILL then the marker, duplicate DO is silent" do
    wire = open(offer: false)
    conn = TestPipeline.conn_pid(wire)
    silent(wire)

    assert :ok = TestPipeline.send_bytes(wire, @do_)
    {shadow, [{:will, 86}]} = QMethod.inbound(QMethod.new(), {:do, 86}, true)
    assert {:ok, @will} = TestPipeline.recv(wire)
    assert {:ok, @marker} = TestPipeline.recv(wire)
    assert_receive {:alchemy_mccp, :negotiated, {:do, 86}, state}, 1_000
    assert state == QMethod.state(shadow, :us, 86)
    assert state == {:yes, :empty}
    assert Connection.info(conn).options[86].local == :yes

    assert :ok = TestPipeline.send_bytes(wire, @do_)
    silent(wire)
    refute_received {:alchemy_mccp, _, _, _}
  end

  test "S2 unsolicited WILL 86 is refused every time and WONT is silent" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)
    assert {:ok, @will} = TestPipeline.recv(wire)

    shadow =
      Enum.reduce(1..3, QMethod.new(), fn _, shadow ->
        assert :ok = TestPipeline.send_bytes(wire, @will_remote)
        {shadow, [{:dont, 86}]} = QMethod.inbound(shadow, {:will, 86}, false)
        assert {:ok, @dont} = TestPipeline.recv(wire)
        assert_receive {:alchemy_mccp, :negotiated, {:will, 86}, state}, 1_000
        assert state == QMethod.state(shadow, :him, 86)
        assert state == {:no, :empty}
        assert Connection.info(conn).options[86].remote == :no
        shadow
      end)

    assert :ok = TestPipeline.send_bytes(wire, @wont_remote)
    silent(wire)
    assert QMethod.state(shadow, :him, 86) == {:no, :empty}
    assert Connection.info(conn).options[86].remote == :no
    assert Connection.info(conn).options[86].local == :wantyes
  end

  defp empty_stream_trailer do
    z = :zlib.open()

    try do
      :ok = :zlib.deflateInit(z)
      trailer = IO.iodata_to_binary(:zlib.deflate(z, [], :finish))
      :ok = :zlib.deflateEnd(z)
      trailer
    after
      :zlib.close(z)
    end
  end
end
