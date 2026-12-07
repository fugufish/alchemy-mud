defmodule AlchemyCore.NotifierRouteOrderingTest do
  use AlchemyCore.NotifierCase, async: false

  defmodule BarrierReceiver do
    def deliver(delivery, {parent, blocked_route}) do
      send(parent, {:delivery_started, self(), delivery})

      if delivery.route_key == blocked_route and delivery.sequence == 1 do
        receive do
          {:release, id} when id == delivery.id -> :ok
        after
          15_000 -> {:error, :barrier_timeout}
        end
      else
        :ok
      end
    end
  end

  test "a blocked route stays pending while a second route progresses" do
    route = unique_route()
    other = unique_route()
    receiver = {BarrierReceiver, {self(), route}}

    common = [
      poll_interval_ms: 100,
      lease_ms: 25_000,
      receiver_timeout_ms: 20_000,
      receiver: receiver
    ]

    first_instance =
      start_notifier(
        Keyword.merge(
          [name: {:via, Registry, {AlchemyCore.Registry, {__MODULE__, :first}}}],
          common
        )
      )

    second_instance =
      start_notifier(
        Keyword.merge(
          [name: {:via, Registry, {AlchemyCore.Registry, {__MODULE__, :second}}}],
          common
        )
      )

    :ok = AlchemyCore.Notifier.await_listening(first_instance, 5_000)
    :ok = AlchemyCore.Notifier.await_listening(second_instance, 5_000)

    first = enqueue_inbound(route, %{n: 1})
    second = enqueue_inbound(route, %{n: 2})
    independent = enqueue_inbound(other)
    assert first.sequence == 1
    assert second.sequence == 2

    assert_receive {:delivery_started, blocked_worker, %{id: first_id, sequence: 1}}, 5_000
    assert first_id == first.id
    assert_receive {:delivery_started, _other_worker, %{id: independent_id}}, 5_000
    assert independent_id == independent.id

    assert %{rows: [["pending"]]} =
             Repo.query!("SELECT state FROM notifier_messages WHERE id = $1", [second.id])

    send(blocked_worker, {:release, first.id})
    assert_receive {:delivery_started, _next_worker, %{id: second_id, sequence: 2}}, 5_000
    assert second_id == second.id
  end
end
