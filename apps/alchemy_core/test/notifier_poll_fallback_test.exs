defmodule AlchemyCore.NotifierPollFallbackTest.Receiver do
  def deliver(delivery, parent) do
    send(parent, {:polled_delivery, delivery})
    :ok
  end
end

defmodule AlchemyCore.NotifierPollFallbackTest do
  use AlchemyCore.NotifierCase, async: false

  test "poller delivers while listener reconnect is suppressed" do
    route = unique_route()

    notifier =
      start_notifier(
        name: {:via, Registry, {AlchemyCore.Registry, {__MODULE__, make_ref()}}},
        poll_interval_ms: 120_000,
        receiver: {__MODULE__.Receiver, self()}
      )

    assert :ok = AlchemyCore.Notifier.await_listening(notifier, 5_000)
    AlchemyCore.Notifier.pause_listener(notifier)
    listener = AlchemyCore.Notifier.child(notifier, :listener)
    assert :sys.get_state(listener).paused

    poller = AlchemyCore.Notifier.child(notifier, :poller)
    assert :ok = AlchemyCore.Notifier.Poller.sync(poller)
    await_idle(poller, System.monotonic_time(:millisecond) + 5_000)
    assert :ok = AlchemyCore.Notifier.Poller.sync(poller)

    %{id: id} = enqueue_inbound(route)
    assert :ok = AlchemyCore.Notifier.Poller.sync(poller)

    # The explicit tick exercises periodic reconciliation; this window detects a broken listener pause.
    refute_receive {:polled_delivery, %{route_key: ^route}}, 300
    send(poller, :tick)
    assert_receive {:polled_delivery, %{route_key: ^route, id: ^id}}, 5_000
    assert :sys.get_state(listener).paused
  end

  defp await_idle(poller, deadline) do
    state = :sys.get_state(poller)

    if MapSet.size(state.busy) == 0 do
      :ok
    else
      if System.monotonic_time(:millisecond) >= deadline do
        flunk("poller did not become idle: #{inspect(state)}")
      end

      Process.sleep(10)
      await_idle(poller, deadline)
    end
  end
end
