defmodule AlchemyCore.TickSchedulerEventOrderingTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EventBusHelpers, as: Helpers
  alias AlchemyCore.TickSchedulerHelpers, as: Sched

  test "S5 tick-emitted and independent events for one target are handled serially in route order" do
    Sched.attach_telemetry()
    ctx = Sched.start_scheduler(interval_ms: 100)
    parent = self()
    target = make_ref()
    system = Helpers.unique(:emitter)
    subscription_id = Helpers.unique(:entity)
    active = :atomics.new(1, [])
    overlap = :atomics.new(1, [])

    # Round 1 holds the first tick-emitted event; round 2 holds the first
    # independent one. Each held event keeps the target busy while the other
    # kind of event is submitted to it.
    hold_tick = Helpers.start_barrier()
    hold_independent = Helpers.start_barrier()
    holds = %{{:tick, 1} => hold_tick, {:independent, 2} => hold_independent}

    handler = fn event ->
      if :atomics.add_get(active, 1, 1) > 1, do: :atomics.add(overlap, 1, 1)

      try do
        %{from: from, n: n} = event.payload
        send(parent, {:entity_started, from, n, self()})

        if barrier = holds[{from, n}] do
          send(barrier, {:wait, self()})

          receive do
            {:released, ^barrier} -> :ok
          end
        end

        send(parent, {:entity_seen, from, n, event.seq, event})
        :ok
      after
        :atomics.sub(active, 1, 1)
      end
    end

    assert {:ok, ^subscription_id} =
             Helpers.subscribe(%{
               id: subscription_id,
               filter: %{target: target},
               mode: :sync,
               handler: handler
             })

    Helpers.on_exit_unsubscribe(subscription_id)

    assert {:ok, ^system} =
             Sched.subscribe_system(
               ctx,
               Sched.system_spec(system, %{pid: self(), tag: system, emit_to: target})
             )

    # Round 1: the tick path reaches the target first and is held there.
    Sched.tick(ctx)
    assert_receive {:tick, ^system, 1, tick_1}, 5_000
    Sched.await_completion(ctx, system, 1)
    assert_receive {:entity_started, :tick, 1, route}, 5_000

    independent_1 = Task.async(fn -> dispatch_independent(target, 1) end)
    await_queued(route, 1)
    refute_received {:entity_started, :independent, 1, _}
    Helpers.release(hold_tick)
    Task.await(independent_1, 5_000)

    # Round 2: an independent event is held while the tick path submits.
    independent_2 = Task.async(fn -> dispatch_independent(target, 2) end)
    assert_receive {:entity_started, :independent, 2, ^route}, 5_000

    Sched.tick(ctx)
    assert_receive {:tick, ^system, 2, tick_2}, 5_000
    Sched.await_completion(ctx, system, 2)
    await_queued(route, 1)
    refute_received {:entity_started, :tick, 2, _}
    Helpers.release(hold_independent)
    Task.await(independent_2, 5_000)

    seen = receive_seen(4, [])
    assert :atomics.get(overlap, 1) == 0

    # One route worker handled every event, one at a time, in submission order.
    assert Enum.map(seen, fn {from, n, seq, _event} -> {from, n, seq} end) == [
             {:tick, 1, 1},
             {:independent, 1, 2},
             {:independent, 2, 3},
             {:tick, 2, 4}
           ]

    # Tick-emitted events are caused by their tick and share its correlation.
    for {{:tick, _n, _seq, event}, cause} <- [
          {Enum.at(seen, 0), tick_1},
          {Enum.at(seen, 3), tick_2}
        ] do
      assert event.type == :tick_entity_event
      assert event.causation_id == cause.id
      assert event.correlation_id == cause.correlation_id
    end
  end

  defp dispatch_independent(target, n) do
    attrs =
      Helpers.envelope(%{
        type: :independent_entity_event,
        target: target,
        payload: %{from: :independent, n: n}
      })

    assert {:ok, _event, _results} = Helpers.dispatch(attrs)
  end

  # Waits until the held route worker has `count` submissions queued behind
  # the event it is handling.
  defp await_queued(route, count, attempts \\ 500)

  defp await_queued(route, count, 0),
    do: flunk("route #{inspect(route)} never had #{count} queued submissions")

  defp await_queued(route, count, attempts) do
    case Process.info(route, :message_queue_len) do
      {:message_queue_len, len} when len >= count ->
        :ok

      _ ->
        Process.sleep(2)
        await_queued(route, count, attempts - 1)
    end
  end

  defp receive_seen(0, acc), do: Enum.reverse(acc)

  defp receive_seen(left, acc) do
    receive do
      {:entity_seen, from, n, seq, event} -> receive_seen(left - 1, [{from, n, seq, event} | acc])
    after
      5_000 -> flunk("timed out waiting for entity events, #{left} still missing")
    end
  end
end
