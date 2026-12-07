defmodule AlchemyEcho.UnsolicitedWillTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.{Connection, TestPipeline}

  @handler Module.concat([AlchemyEcho, Handler])

  test "S8 each unsolicited WILL 1 is refused once with DONT 1" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)

    assert :ok = TestPipeline.send_bytes(wire, <<255, 251, 1>>)
    assert {:ok, <<255, 254, 1>>} = TestPipeline.recv(wire)
    assert_receive {:alchemy_echo, :negotiated, {:will, 1}, {:no, :empty}}
    assert Connection.info(conn).options[1].remote == :no
    refute_output(wire)

    assert :ok = TestPipeline.send_bytes(wire, <<255, 251, 1>>)
    assert {:ok, <<255, 254, 1>>} = TestPipeline.recv(wire)
    assert_receive {:alchemy_echo, :negotiated, {:will, 1}, {:no, :empty}}
    assert Connection.info(conn).options[1].remote == :no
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
