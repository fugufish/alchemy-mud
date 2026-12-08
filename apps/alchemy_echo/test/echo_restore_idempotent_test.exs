defmodule AlchemyEcho.RestoreIdempotentTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.{Connection, TestPipeline}

  @echo Module.concat([AlchemyEcho])
  @handler Module.concat([AlchemyEcho, Handler])

  test "S6 three restores from :yes emit one WONT" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)

    assert :ok = apply(@echo, :suppress, [conn])
    assert {:ok, <<255, 251, 1>>} = TestPipeline.recv(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 1>>)
    assert_receive {:alchemy_echo, :negotiated, {:do, 1}, {:yes, :empty}}
    assert Connection.info(conn).options[1].local == :yes
    refute_output(wire)

    for _ <- 1..3 do
      assert :ok = apply(@echo, :restore, [conn])
      assert_receive {:alchemy_echo, :negotiated, {:request, :wont, 1}, {:wantno, :empty}}
    end

    assert {:ok, <<255, 252, 1>>} = TestPipeline.recv(wire)
    refute_output(wire)
    assert Process.alive?(conn)
    assert Connection.info(conn).options[1].local == :wantno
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
