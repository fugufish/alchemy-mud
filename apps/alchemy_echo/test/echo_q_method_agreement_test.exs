defmodule AlchemyEcho.QMethodAgreementTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.{Connection, TestPipeline}

  @echo Module.concat([AlchemyEcho])
  @handler Module.concat([AlchemyEcho, Handler])

  test "S3 suppress and restore agree with core through :wantyes, :yes, :wantno and :no" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)

    assert :ok = suppress(conn)
    assert {:ok, <<255, 251, 1>>} = TestPipeline.recv(wire)
    assert_receive {:alchemy_echo, :negotiated, {:request, :will, 1}, {:wantyes, :empty}}
    assert Connection.info(conn).options[1].local == :wantyes
    assert queued(wire) == []

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 1>>)
    assert_receive {:alchemy_echo, :negotiated, {:do, 1}, {:yes, :empty}}
    assert Connection.info(conn).options[1].local == :yes
    refute_output(wire)

    assert :ok = restore(conn)
    assert {:ok, <<255, 252, 1>>} = TestPipeline.recv(wire)
    assert_receive {:alchemy_echo, :negotiated, {:request, :wont, 1}, {:wantno, :empty}}
    assert Connection.info(conn).options[1].local == :wantno
    assert queued(wire) == []

    assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 1>>)
    assert_receive {:alchemy_echo, :negotiated, {:dont, 1}, {:no, :empty}}
    assert Connection.info(conn).options[1].local == :no
    assert Connection.info(conn).options[1].remote == :no
    refute_output(wire)
  end

  test "only the :us side is subject to the ECHO negotiation timer" do
    wire = open(negotiation_timeout_ms: 150, idle_timeout_ms: 5_000)
    conn = TestPipeline.conn_pid(wire)
    started = System.monotonic_time(:millisecond)

    assert :ok = suppress(conn)
    assert {:ok, <<255, 251, 1>>} = TestPipeline.recv(wire)
    assert_receive {:alchemy_echo, :negotiated, {:timeout, 1}, {:no, :empty}}, 1_000

    elapsed = System.monotonic_time(:millisecond) - started
    assert elapsed >= 100
    assert Connection.info(conn).options[1].local == :no
    assert Connection.info(conn).options[1].remote == :no
    refute_receive {:alchemy_echo, :negotiated, {:timeout, 1}, _}, 200
    refute_output(wire)
    assert Process.alive?(conn)

    refused = open(negotiation_timeout_ms: 80, idle_timeout_ms: 5_000)
    refused_conn = TestPipeline.conn_pid(refused)
    assert :ok = TestPipeline.send_bytes(refused, <<255, 251, 1>>)
    assert {:ok, <<255, 254, 1>>} = TestPipeline.recv(refused)
    assert Connection.info(refused_conn).options[1].remote == :no
    refute_receive {:alchemy_echo, :negotiated, {:timeout, 1}, _}, 200
    refute_output(refused)
    assert Process.alive?(refused_conn)
  end

  test "restore during an outstanding suppress is queued, then sent as one WONT after DO" do
    {wire, conn} = suppress_then_restore()

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 1>>)
    assert {:ok, <<255, 252, 1>>} = TestPipeline.recv(wire)
    assert_receive {:alchemy_echo, :negotiated, {:do, 1}, {:wantno, :empty}}
    assert Connection.info(conn).options[1].local == :wantno
    refute_output(wire)
    assert Process.alive?(conn)
  end

  test "restore during an outstanding suppress settles :no without a WONT after DONT" do
    {wire, conn} = suppress_then_restore()

    assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 1>>)
    assert_receive {:alchemy_echo, :negotiated, {:dont, 1}, {:no, :empty}}
    assert Connection.info(conn).options[1].local == :no
    refute_output(wire)
    assert Process.alive?(conn)
  end

  defp suppress_then_restore do
    wire = open()
    conn = TestPipeline.conn_pid(wire)

    assert :ok = suppress(conn)
    assert {:ok, <<255, 251, 1>>} = TestPipeline.recv(wire)
    assert_receive {:alchemy_echo, :negotiated, {:request, :will, 1}, {:wantyes, :empty}}

    assert :ok = restore(conn)
    assert_receive {:alchemy_echo, :negotiated, {:request, :wont, 1}, {:wantyes, :opposite}}
    assert Connection.info(conn).options[1].local == :wantyes
    refute_output(wire)
    {wire, conn}
  end

  defp open(overrides \\ []) do
    TestPipeline.open(
      :test_transport,
      Keyword.merge(
        [
          handlers: [{@handler, notify: self()}],
          session: {AlchemyCore.TestSession, notify: self()}
        ],
        overrides
      )
    )
  end

  defp suppress(conn), do: apply(@echo, :suppress, [conn])
  defp restore(conn), do: apply(@echo, :restore, [conn])

  defp queued(wire) do
    wire.client |> :sys.get_state() |> Map.fetch!(:output) |> :queue.to_list()
  end

  defp refute_output(wire) do
    Process.sleep(30)
    assert queued(wire) == []
  end
end
