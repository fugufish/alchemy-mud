defmodule AlchemyCore.NotifierReceiverTimeoutTest do
  use AlchemyCore.NotifierCase, async: false

  defmodule BlockingReceiver do
    def deliver(_delivery, _arg) do
      receive do
        :never -> :ok
      end
    end
  end

  test "receiver timeouts charge failures promptly without stopping the notifier" do
    result = enqueue_inbound(unique_route())
    handler_id = "receiver-timeout-#{System.unique_integer([:positive])}"

    :ok =
      :telemetry.attach(
        handler_id,
        [:alchemy, :notifier, :message, :failed],
        fn _event, _measurements, metadata, parent -> send(parent, {:failed, metadata.id}) end,
        self()
      )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    notifier =
      start_notifier(
        name: {:via, Registry, {AlchemyCore.Registry, {__MODULE__, make_ref()}}},
        poll_interval_ms: 50,
        lease_ms: 5_000,
        receiver_timeout_ms: 100,
        retry_base_ms: 100,
        max_attempts: 4,
        worker_count: 1,
        receiver: {BlockingReceiver, nil}
      )

    id = result.id
    for _ <- 1..4, do: assert_receive({:failed, ^id}, 3_000)

    assert %{rows: [["dead_letter", 4, 4]]} =
             Repo.query!(
               "SELECT state, attempts, failure_count FROM notifier_messages WHERE id = $1",
               [result.id]
             )

    assert Process.alive?(notifier)
  end
end
