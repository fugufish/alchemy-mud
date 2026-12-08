defmodule AlchemyEcho.QMethodCrossedOfferTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.{Connection, TestPipeline}

  @echo Module.concat([AlchemyEcho])
  @handler Module.concat([AlchemyEcho, Handler])

  test "S4 a peer DO crossed with suppress settles :yes in at most two replies" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)

    assert :ok = apply(@echo, :suppress, [conn])
    assert {:ok, <<255, 251, 1>>} = TestPipeline.recv(wire)

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 1>>)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 1>>)

    extra = drain_at_most(wire, 3)
    assert byte_size(extra) <= 3
    refute_output(wire)

    assert_receive {:alchemy_echo, :negotiated, {:do, 1}, {:yes, :empty}}
    assert Connection.info(conn).options[1].local == :yes
    refute_received {:alchemy_echo, :negotiated, {:do, 1}, {:wantyes, _}}
    refute_received {:alchemy_echo, :negotiated, {:do, 1}, {:wantno, _}}
    refute_received {:alchemy_echo, :negotiated, {:do, 1}, {:no, _}}
  end

  defp open do
    TestPipeline.open(:test_transport,
      handlers: [{@handler, notify: self()}],
      session: {AlchemyCore.TestSession, notify: self()}
    )
  end

  defp drain_at_most(wire, max_bytes),
    do: drain_at_most(wire, max_bytes, <<>>, System.monotonic_time(:millisecond) + 50)

  defp drain_at_most(wire, max_bytes, acc, deadline) do
    queued = wire.client |> :sys.get_state() |> Map.fetch!(:output) |> :queue.to_list()

    cond do
      queued != [] ->
        assert {:ok, chunk} = TestPipeline.recv(wire)
        acc = acc <> chunk
        assert byte_size(acc) <= max_bytes
        drain_at_most(wire, max_bytes, acc, deadline)

      System.monotonic_time(:millisecond) < deadline ->
        Process.sleep(10)
        drain_at_most(wire, max_bytes, acc, deadline)

      true ->
        acc
    end
  end

  defp refute_output(wire) do
    Process.sleep(30)

    assert wire.client |> :sys.get_state() |> Map.fetch!(:output) |> :queue.to_list() == []
  end
end
