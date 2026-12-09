defmodule AlchemyCore.EventBusStaleRouteTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EventBus
  alias AlchemyCore.EventBus.Route
  alias AlchemyCore.EventBusHelpers, as: Helpers

  test "dispatch/2 replaces a dead registered route and keeps it after cleanup" do
    with_stale_route(fn topic ->
      assert {:ok, _event, [_]} = EventBus.dispatch(event_attrs(topic, 2))
      assert_received {:handled, 2}
    end)
  end

  test "emit/1 replaces a dead registered route and keeps it after cleanup" do
    with_stale_route(fn topic ->
      assert {:ok, _} = EventBus.emit(event_attrs(topic, 2))
      assert_receive {:handled, 2}, 1_000
    end)
  end

  # Suspends the single registry partition so its EXIT cleanup cannot run,
  # then kills the route worker. `try/after` resumes on every exit, including
  # a failed assertion, so later tests never see a frozen registry.
  defp with_stale_route(send_second) when is_function(send_second, 1) do
    partition = registry_partition()
    topic = Helpers.unique(:topic)
    id = Helpers.unique(:sub)
    parent = self()

    assert {:ok, ^id} =
             EventBus.subscribe(%{
               id: id,
               filter: %{topic: topic},
               mode: :sync,
               handler: fn event ->
                 send(parent, {:handled, event.payload.n})
                 :ok
               end
             })

    Helpers.on_exit_unsubscribe(id)

    assert {:ok, _, [_]} = EventBus.dispatch(event_attrs(topic, 1))
    assert_received {:handled, 1}
    old = Route.whereis({:topic, topic})
    assert is_pid(old)

    new_pid =
      try do
        :ok = :sys.suspend(partition)
        ref = Process.monitor(old)
        Process.exit(old, :kill)
        assert_receive {:DOWN, ^ref, :process, ^old, :killed}
        assert Route.whereis({:topic, topic}) == old

        send_second.(topic)

        pid = Route.whereis({:topic, topic})
        assert is_pid(pid)
        assert pid != old
        assert Process.alive?(pid)
        pid
      after
        :sys.resume(partition)
      end

    # A system message is handled only after the regular messages queued
    # ahead of it, including the killed route's EXIT.
    :sys.get_state(partition)
    assert Route.whereis({:topic, topic}) == new_pid

    assert {:ok, event, [_]} = EventBus.dispatch(event_attrs(topic, 3))
    assert event.seq == 2
    assert_received {:handled, 3}
    assert Route.whereis({:topic, topic}) == new_pid
  end

  defp registry_partition do
    partitions =
      for {_, pid, _, _} <- Supervisor.which_children(AlchemyCore.Registry), is_pid(pid), do: pid

    assert [partition] = partitions
    partition
  end

  defp event_attrs(topic, n) do
    Helpers.envelope(%{topic: topic, target: nil, payload: %{n: n}})
  end
end
