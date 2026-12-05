defmodule AlchemyCore.ConnectionNegotiationTest do
  use ExUnit.Case, async: false
  alias AlchemyCore.TestPipeline, as: Pipeline

  test "S14 unanswered offer times out while connection stays open" do
    wire = offer(200, 5_000)
    t_offer = receive_offer(wire)
    assert_timeout_between(t_offer, 200, 1_200)
    conn = Pipeline.conn_pid(wire)
    assert Process.alive?(conn)
    assert :ok = Pipeline.send_bytes(wire, "alive\r\n")
    assert_receive {:session_frame, ^conn, {:line, "alive"}}, 1_000
  end

  test "S14 ordinary inbound traffic does not reset negotiation timer" do
    wire = offer(500, 5_000)
    t_offer = receive_offer(wire)
    Process.sleep(400)
    t_ping = now()
    assert t_ping - t_offer < 500
    assert :ok = Pipeline.send_bytes(wire, "ping\r\n")
    refute_receive {:negotiated, {:timeout, 232}}, 0
    t_timeout = assert_timeout_between(t_offer, 500, 800)
    assert t_timeout < t_ping + 500
  end

  test "S14 negotiation timeout does not reset idle timer" do
    wire = offer(600, 1_500)
    t_offer = receive_offer(wire)
    assert :ok = Pipeline.send_bytes(wire, "ping\r\n")
    t_last = now()
    assert_timeout_between(t_offer, 600, 1_100)
    assert :ok = Pipeline.await_closed(wire, 2_000)
    elapsed = now() - t_last
    assert elapsed >= 1_450 and elapsed <= 1_950
  end

  test "S15 transform activates only after accepting negotiation reply" do
    wire =
      Pipeline.open(:test_transport,
        handlers: [AlchemyCore.TestProtocol.Gated],
        session: AlchemyCore.TestEchoSession
      )

    conn = Pipeline.conn_pid(wire)
    assert :ok = apply(AlchemyCore.Connection, :push, [conn, {:text, "a"}])
    assert {:ok, "a"} = Pipeline.recv(wire)
    assert :ok = Pipeline.send_bytes(wire, <<255, 253, 231>>)
    assert {:ok, <<255, 251, 231>>} = Pipeline.recv(wire)
    assert :ok = apply(AlchemyCore.Connection, :push, [conn, {:text, "b"}])
    assert {:ok, "[b]"} = Pipeline.recv(wire)
  end

  defp offer(negotiation_ms, idle_ms) do
    Pipeline.open(:test_transport,
      handlers: [{AlchemyCore.TestProtocol.Offer, notify: self()}],
      session: {AlchemyCore.TestSession, notify: self()},
      negotiation_timeout_ms: negotiation_ms,
      idle_timeout_ms: idle_ms
    )
  end

  defp receive_offer(wire) do
    assert {:ok, <<255, 251, 232>>} = Pipeline.recv(wire)
    now()
  end

  defp assert_timeout_between(started, low, high) do
    assert_receive {:negotiated, {:timeout, 232}}, high
    finished = now()
    assert finished - started >= low - 50
    assert finished - started <= high
    finished
  end

  defp now, do: System.monotonic_time(:millisecond)
end
