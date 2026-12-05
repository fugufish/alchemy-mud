defmodule AlchemyCore.BackpressureTest do
  use ExUnit.Case, async: false
  alias AlchemyCore.TestPipeline, as: Pipeline
  alias AlchemyCore.TestTransport

  @event [:alchemy, :connection, :slow_client_disconnect]

  test "S9 stalled memory transport disconnects and emits one metric" do
    wire = Pipeline.open(:test_transport, max_output_queue_bytes: 32_768)
    conn = Pipeline.conn_pid(wire)
    :ok = TestTransport.stall(wire.client)

    with_telemetry(fn ->
      assert {:error, :slow_client} = push_until_slow(conn, 64)
      assert_event(conn, AlchemyCore.TestTransport)
      assert :ok = TestTransport.await_closed(wire.client, 1_000)
    end)
  end

  test "S9 non-reading TCP client disconnects and emits one metric" do
    wire =
      Pipeline.open(:tcp,
        max_output_queue_bytes: 32_768,
        session: {AlchemyCore.TestSession, notify: self()}
      )

    conn = Pipeline.conn_pid(wire)

    with_telemetry(fn ->
      assert {:error, :slow_client} = push_until_slow(conn, 4_096)
      assert_event(conn, AlchemyCore.Transport.ThousandIsland)
      Pipeline.assert_closed(wire, 10_000)
    end)
  end

  for driver <- [:test_transport, :tcp] do
    test "S10 healthy #{driver} connection survives another client's backpressure" do
      driver = unquote(driver)

      slow =
        Pipeline.open(driver,
          max_output_queue_bytes: 32_768,
          session: {AlchemyCore.TestEchoSession, notify: self()}
        )

      slow_conn = Pipeline.conn_pid(slow)
      healthy = healthy_connection(slow)
      maybe_stall(slow)

      round_trips(healthy, 10)
      assert {:error, :slow_client} = push_until_slow(slow_conn, push_limit(slow))
      round_trips(healthy, 10)
      Pipeline.close(healthy)
    end
  end

  defp healthy_connection(%{driver: :tcp} = slow), do: Pipeline.connect_to(slow)

  defp healthy_connection(%{driver: :test_transport}),
    do: Pipeline.open(:test_transport, session: AlchemyCore.TestEchoSession)

  defp maybe_stall(%{driver: :test_transport, client: client}), do: TestTransport.stall(client)
  defp maybe_stall(%{driver: :tcp}), do: :ok
  defp push_limit(%{driver: :test_transport}), do: 64
  defp push_limit(%{driver: :tcp}), do: 4_096

  defp round_trips(wire, count) do
    Enum.each(1..count, fn index ->
      line = "line#{index}"
      assert :ok = Pipeline.send_bytes(wire, [line, "\r\n"])
      assert {:ok, expected} = Pipeline.recv(wire)
      assert expected == "<<#{line}>>\r\n"
    end)
  end

  defp push_until_slow(conn, limit) do
    Enum.reduce_while(1..limit, :ok, fn _, _ ->
      case apply(AlchemyCore.Connection, :push, [conn, {:text, :binary.copy("A", 16_384)}]) do
        :ok -> {:cont, :ok}
        result -> {:halt, result}
      end
    end)
  end

  defp with_telemetry(fun) do
    id = {__MODULE__, make_ref()}

    :ok =
      :telemetry.attach(
        id,
        @event,
        fn _, measurements, metadata, pid ->
          send(pid, {:slow_client_event, measurements, metadata})
        end,
        self()
      )

    try do
      fun.()
    after
      :telemetry.detach(id)
    end
  end

  defp assert_event(conn, transport) do
    assert_receive {:slow_client_event, measurements, metadata}, 1_000
    assert measurements.queued_bytes > measurements.limit_bytes
    assert metadata.connection == conn
    assert metadata.transport == transport
    assert is_reference(metadata.connection_id)
    refute_receive {:slow_client_event, _, _}, 200
  end
end
