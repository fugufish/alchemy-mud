defmodule AlchemyEcho.RestoreResuppressTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.{Connection, TestPipeline}

  @echo Module.concat([AlchemyEcho])
  @handler Module.concat([AlchemyEcho, Handler])

  test "S13 restore then re-suppress sends WILL only after the client's DONT" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)

    assert :ok = suppress(conn)
    assert {:ok, <<255, 251, 1>>} = TestPipeline.recv(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 1>>)
    assert_receive {:alchemy_echo, :negotiated, {:do, 1}, {:yes, :empty}}
    assert Connection.info(conn).options[1].local == :yes
    refute_output(wire)

    assert :ok = restore(conn)
    assert {:ok, <<255, 252, 1>>} = TestPipeline.recv(wire)
    assert_receive {:alchemy_echo, :negotiated, {:request, :wont, 1}, {:wantno, :empty}}
    assert Connection.info(conn).options[1].local == :wantno

    assert :ok = suppress(conn)
    assert_receive {:alchemy_echo, :negotiated, {:request, :will, 1}, {:wantno, :opposite}}
    assert Connection.info(conn).options[1].local == :wantno
    refute_output(wire)

    assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 1>>)
    assert {:ok, <<255, 251, 1>>} = TestPipeline.recv(wire)
    assert_receive {:alchemy_echo, :negotiated, {:dont, 1}, {:wantyes, :empty}}
    assert Connection.info(conn).options[1].local == :wantyes
    refute_output(wire)

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 1>>)
    assert_receive {:alchemy_echo, :negotiated, {:do, 1}, {:yes, :empty}}
    assert Connection.info(conn).options[1].local == :yes
    refute_output(wire)
    assert Process.alive?(conn)
  end

  defp open do
    TestPipeline.open(:test_transport,
      handlers: [{@handler, notify: self()}],
      session: {AlchemyCore.TestSession, notify: self()}
    )
  end

  defp suppress(conn), do: apply(@echo, :suppress, [conn])
  defp restore(conn), do: apply(@echo, :restore, [conn])

  defp refute_output(wire) do
    Process.sleep(30)

    assert wire.client |> :sys.get_state() |> Map.fetch!(:output) |> :queue.to_list() == []
  end
end
