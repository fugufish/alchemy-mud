defmodule AlchemyEcho.UnsolicitedDoTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.{Connection, TestPipeline}

  @handler Module.concat([AlchemyEcho, Handler])

  test "S7 each unsolicited DO 1 is refused once with WONT 1" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 1>>)
    assert {:ok, <<255, 252, 1>>} = TestPipeline.recv(wire)
    assert_receive {:alchemy_echo, :negotiated, {:do, 1}, {:no, :empty}}
    assert Connection.info(conn).options[1].local == :no
    refute_output(wire)

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 1>>)
    assert {:ok, <<255, 252, 1>>} = TestPipeline.recv(wire)
    assert_receive {:alchemy_echo, :negotiated, {:do, 1}, {:no, :empty}}
    assert Connection.info(conn).options[1].local == :no
    refute_output(wire)
    assert Process.alive?(conn)
  end

  defp open do
    TestPipeline.open(:test_transport,
      handlers: [{@handler, notify: self()}],
      session: {AlchemyCore.TestSession, notify: self()}
    )
  end

  defp refute_output(wire) do
    Process.sleep(30)

    assert wire.client |> :sys.get_state() |> Map.fetch!(:output) |> :queue.to_list() == []
  end
end
