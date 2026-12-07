defmodule AlchemyCore.NotifierDeliveryTest.Receiver do
  def deliver(delivery, parent) do
    send(parent, {:delivered, delivery})
    :ok
  end
end

defmodule AlchemyCore.NotifierDeliveryTest do
  use AlchemyCore.NotifierCase, async: false

  test "LISTEN notification wakes delivery before the long poll interval" do
    route = unique_route()

    notifier =
      start_notifier(
        name: {:via, Registry, {AlchemyCore.Registry, {__MODULE__, make_ref()}}},
        poll_interval_ms: 30_000,
        receiver: {__MODULE__.Receiver, self()}
      )

    assert :ok = AlchemyCore.Notifier.await_listening(notifier, 5_000)
    result = enqueue_inbound(route)
    assert_receive {:delivered, %{id: id, route_key: ^route}}, 5_000
    assert id == result.id
  end
end
