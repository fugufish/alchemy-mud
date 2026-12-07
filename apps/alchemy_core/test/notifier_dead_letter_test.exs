defmodule AlchemyCore.NotifierDeadLetterTest.Receiver do
  def deliver(delivery, parent) do
    send(parent, {:delivery_failed, delivery.id})
    {:error, :poison}
  end
end

defmodule AlchemyCore.NotifierDeadLetterTest.ClosedSessionReceiver do
  def deliver(delivery, parent) do
    send(parent, {:closed_session, delivery.id})
    {:error, :closed_session}
  end
end

defmodule AlchemyCore.NotifierDeadLetterTest.RouteDownReceiver do
  def deliver(delivery, parent) do
    send(parent, {:route_down_attempt, delivery.id})
    {:error, {:route_down, :test_unavailable}}
  end
end

defmodule AlchemyCore.NotifierDeadLetterTest do
  use AlchemyCore.NotifierCase, async: false

  @failed_event [:alchemy, :notifier, :message, :failed]
  @dead_lettered_event [:alchemy, :notifier, :message, :dead_lettered]

  test "poison message dead-letters after three chargeable failures and releases its route" do
    route = unique_route()
    handler_id = "dead-letter-#{System.unique_integer([:positive])}"
    attach_transition_events(handler_id, self())
    on_exit(fn -> :telemetry.detach(handler_id) end)

    start_notifier(
      name: {:via, Registry, {AlchemyCore.Registry, {__MODULE__, make_ref()}}},
      poll_interval_ms: 75,
      max_attempts: 3,
      retry_base_ms: 100,
      receiver: {__MODULE__.Receiver, self()}
    )

    poison = enqueue_inbound(route)

    for _ <- 1..3 do
      assert_receive {:delivery_failed, id}, 5_000
      assert id == poison.id
      assert_receive {:notifier_event, @failed_event, %{count: 1}, _metadata}, 5_000
    end

    assert_receive {:notifier_event, @dead_lettered_event, %{count: 1}, _metadata}, 5_000
    later = enqueue_inbound(route)

    assert %{rows: [["dead_letter"]]} =
             Repo.query!("SELECT state FROM notifier_messages WHERE id = $1", [poison.id])

    assert_receive {:delivery_failed, later_id}, 5_000
    assert later_id == later.id
  end

  test "an inbound closed session charges a failure instead of postponing" do
    result = enqueue_inbound(unique_route())

    notifier =
      start_notifier(
        name: {:via, Registry, {AlchemyCore.Registry, {__MODULE__, make_ref()}}},
        poll_interval_ms: 75,
        lease_ms: 10_000,
        receiver_timeout_ms: 5_000,
        retry_base_ms: 30_000,
        receiver: {__MODULE__.ClosedSessionReceiver, self()}
      )

    assert_receive {:closed_session, id}, 5_000
    assert id == result.id
    AlchemyCore.Notifier.pause(notifier)

    assert_eventually(fn ->
      case Repo.query!(
             "SELECT state, attempts, failure_count, postponements FROM notifier_messages WHERE id = $1",
             [result.id]
           ) do
        %{rows: [["pending", 1, 1, 0]]} -> true
        _ -> false
      end
    end)
  end

  test "a young route-down delivery is postponed without charging an attempt" do
    result = enqueue_inbound(unique_route())

    notifier =
      start_notifier(
        name: {:via, Registry, {AlchemyCore.Registry, {__MODULE__, make_ref()}}},
        poll_interval_ms: 100,
        lease_ms: 10_000,
        receiver_timeout_ms: 5_000,
        receiver: {__MODULE__.RouteDownReceiver, self()}
      )

    assert_receive {:route_down_attempt, id}, 5_000
    assert id == result.id
    AlchemyCore.Notifier.pause(notifier)

    assert_eventually(fn ->
      case Repo.query!(
             "SELECT state, attempts, failure_count, inserted_at > clock_timestamp() - interval '5 minutes' FROM notifier_messages WHERE id = $1",
             [result.id]
           ) do
        %{rows: [["pending", 0, 0, true]]} -> true
        _ -> false
      end
    end)
  end

  test "a route-down message older than five minutes is charged and dead-lettered" do
    handler_id = "route-down-#{System.unique_integer([:positive])}"
    attach_transition_events(handler_id, self())
    on_exit(fn -> :telemetry.detach(handler_id) end)
    result = enqueue_inbound(unique_route())

    Repo.query!(
      "UPDATE notifier_messages SET inserted_at = clock_timestamp() - interval '6 minutes' WHERE id = $1",
      [result.id]
    )

    start_notifier(
      name: {:via, Registry, {AlchemyCore.Registry, {__MODULE__, make_ref()}}},
      poll_interval_ms: 75,
      max_attempts: 3,
      retry_base_ms: 100,
      receiver: {__MODULE__.RouteDownReceiver, self()}
    )

    for _ <- 1..3 do
      assert_receive {:route_down_attempt, id}, 5_000
      assert id == result.id
      assert_receive {:notifier_event, @failed_event, %{count: 1}, _metadata}, 5_000
    end

    assert_receive {:notifier_event, @dead_lettered_event, %{count: 1}, _metadata}, 5_000

    assert %{rows: [["dead_letter", 3, 3]]} =
             Repo.query!(
               "SELECT state, attempts, failure_count FROM notifier_messages WHERE id = $1",
               [result.id]
             )
  end

  defp attach_transition_events(handler_id, parent) do
    :ok =
      :telemetry.attach_many(
        handler_id,
        [@failed_event, @dead_lettered_event],
        fn event, measurements, metadata, target ->
          send(target, {:notifier_event, event, measurements, metadata})
        end,
        parent
      )
  end

  defp assert_eventually(fun, tries \\ 100)

  defp assert_eventually(_fun, 0),
    do: flunk("expected database state did not settle before deadline")

  defp assert_eventually(fun, tries) do
    if fun.() do
      :ok
    else
      Process.sleep(50)
      assert_eventually(fun, tries - 1)
    end
  end
end
