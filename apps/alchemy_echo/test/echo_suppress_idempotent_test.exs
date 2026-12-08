defmodule AlchemyEcho.SuppressIdempotentTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.{Connection, TestPipeline}

  @echo Module.concat([AlchemyEcho])
  @handler Module.concat([AlchemyEcho, Handler])

  test "S5 three suppresses emit one WILL and leave the connection open" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)

    for _ <- 1..3 do
      assert :ok = suppress(conn)
      assert_receive {:alchemy_echo, :negotiated, {:request, :will, 1}, {:wantyes, :empty}}
    end

    assert {:ok, <<255, 251, 1>>} = TestPipeline.recv(wire)
    refute_output(wire)
    assert Process.alive?(conn)
    assert Connection.info(conn).options[1].local == :wantyes

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 1>>)
    assert_receive {:alchemy_echo, :negotiated, {:do, 1}, {:yes, :empty}}
    assert Connection.info(conn).options[1].local == :yes
    refute_output(wire)

    assert :ok = suppress(conn)
    assert_receive {:alchemy_echo, :negotiated, {:request, :will, 1}, {:yes, :empty}}
    refute_output(wire)
    assert Connection.info(conn).options[1].local == :yes
    assert Process.alive?(conn)
  end

  defp open do
    TestPipeline.open(:test_transport,
      handlers: [{@handler, notify: self()}],
      session: {AlchemyCore.TestSession, notify: self()}
    )
  end

  defp suppress(conn), do: apply(@echo, :suppress, [conn])

  defp refute_output(wire) do
    Process.sleep(30)

    assert wire.client |> :sys.get_state() |> Map.fetch!(:output) |> :queue.to_list() == []
  end
end
