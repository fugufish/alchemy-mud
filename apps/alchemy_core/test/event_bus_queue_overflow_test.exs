defmodule AlchemyCore.EventBusQueueOverflowTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EventBusHelpers, as: Helpers

  @dropped [:alchemy, :event_bus, :subscriber, :dropped]
  @queue_limit 5
  @extra_events 30

  test "S7 async overflow drops the newest event and keeps the mailbox bounded" do
    parent = self()
    type = Helpers.unique(:type)
    target = make_ref()
    subscription_id = Helpers.unique(:sub)
    barrier = Helpers.start_barrier()
    on_exit(fn -> Helpers.release(barrier) end)

    Helpers.attach_forwarder(parent, [@dropped])

    handler =
      Helpers.blocking_handler(parent, barrier, fn event ->
        send(parent, {:handled, event.payload.n})
        :ok
      end)

    assert {:ok, ^subscription_id} =
             Helpers.subscribe(%{
               id: subscription_id,
               filter: %{type: type, target: target},
               mode: :async,
               queue_limit: @queue_limit,
               handler: handler
             })

    Helpers.on_exit_unsubscribe(subscription_id)

    assert {:ok, _event, _results} = Helpers.dispatch(event_attrs(type, target, 0))
    assert_receive {:blocked, worker, _event}
    assert is_pid(worker)

    for n <- 1..@extra_events do
      assert {:ok, _event, _results} = Helpers.dispatch(event_attrs(type, target, n))
      assert {:message_queue_len, len} = Process.info(worker, :message_queue_len)
      assert len <= @queue_limit
    end

    drops = drain_drops(subscription_id)
    assert length(drops) == @extra_events - (@queue_limit - 1)
    assert Enum.all?(drops, &(&1.reason == :full))
    assert Enum.all?(drops, &(&1.limit == @queue_limit))

    Helpers.release(barrier)

    handled =
      for _ <- 1..@queue_limit do
        assert_receive {:handled, n}
        n
      end

    assert length(handled) == @queue_limit
    refute_receive {:handled, _n}, 100
  end

  defp event_attrs(type, target, n) do
    Helpers.envelope(%{type: type, target: target, payload: %{n: n}})
  end

  defp drain_drops(subscription_id, acc \\ []) do
    receive do
      {:telemetry, @dropped, _measurements, %{subscription_id: ^subscription_id} = metadata} ->
        drain_drops(subscription_id, [metadata | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
