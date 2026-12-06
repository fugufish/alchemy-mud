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
        poll_interval_ms: 4_000,
        receiver: {__MODULE__.Receiver, self()}
      )

    assert :ok = AlchemyCore.Notifier.await_listening(notifier, 5_000)
    AlchemyCore.Notifier.pause_listener(notifier)
    enqueue_inbound(route)
    refute_receive {:polled_delivery, %{route_key: ^route}}, 300
    assert_receive {:polled_delivery, %{route_key: ^route}}, 8_000
  end
end
