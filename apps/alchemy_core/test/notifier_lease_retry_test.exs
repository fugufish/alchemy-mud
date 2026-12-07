defmodule AlchemyCore.NotifierLeaseRetryTest do
  use AlchemyCore.NotifierCase, async: false

  defmodule BlockingReceiver do
    def deliver(delivery, parent) do
      send(parent, {:claimed, self(), delivery})

      receive do
        {:ack, id} when id == delivery.id -> :ok
      after
        15_000 -> {:error, :barrier_timeout}
      end
    end
  end

  test "a killed worker leaves its lease for expiry and redelivery deduplicates by id" do
    route = unique_route()
    effects = :ets.new(:notifier_deduplicated_effects, [:set, :public])
    result = enqueue_inbound(route)

    owner = start_notifier(instance_opts(:owner))
    assert_receive {:claimed, owner_worker, %{id: id}}, 5_000
    assert id == result.id
    assert :ets.insert_new(effects, {id, :applied})
    worker_ref = Process.monitor(owner_worker)

    assert %{rows: [["leased", true]]} =
             Repo.query!(
               "SELECT state, lease_expires_at > clock_timestamp() FROM notifier_messages WHERE id = $1",
               [id]
             )

    successor = start_notifier(instance_opts(:successor))
    :ok = AlchemyCore.Notifier.await_listening(successor, 5_000)
    refute_receive {:claimed, _worker, %{id: ^id}}, 300

    assert %{rows: [["leased", true]]} =
             Repo.query!(
               "SELECT state, lease_expires_at > clock_timestamp() FROM notifier_messages WHERE id = $1",
               [id]
             )

    Process.exit(owner_worker, :kill)
    assert_receive {:DOWN, ^worker_ref, :process, ^owner_worker, :killed}, 5_000
    GenServer.stop(owner)

    assert %{rows: [["leased", true]]} =
             Repo.query!(
               "SELECT state, lease_expires_at > clock_timestamp() FROM notifier_messages WHERE id = $1",
               [id]
             )

    refute_until_lease_near_expiry(id)

    assert %{rows: [["leased", true]]} =
             Repo.query!(
               "SELECT state, lease_expires_at > clock_timestamp() FROM notifier_messages WHERE id = $1",
               [id]
             )

    assert_receive {:claimed, successor_worker, %{id: ^id}}, 20_000
    refute :ets.insert_new(effects, {id, :applied})
    send(successor_worker, {:ack, id})
    assert [{^id, :applied}] = :ets.tab2list(effects)
  end

  test "normal notifier shutdown leaves the lease until expiry" do
    result = enqueue_inbound(unique_route())
    owner = start_notifier(instance_opts(:normal_owner))
    assert_receive {:claimed, _owner_worker, %{id: id}}, 5_000
    assert id == result.id

    successor = start_notifier(instance_opts(:normal_successor))
    :ok = AlchemyCore.Notifier.await_listening(successor, 5_000)
    GenServer.stop(owner, :normal, 10_000)

    assert %{rows: [["leased", true]]} =
             Repo.query!(
               "SELECT state, lease_expires_at > clock_timestamp() FROM notifier_messages WHERE id = $1",
               [id]
             )

    refute_until_lease_near_expiry(id)
    assert_receive {:claimed, successor_worker, %{id: ^id}}, 20_000
    send(successor_worker, {:ack, id})
  end

  defp instance_opts(key) do
    [
      name: {:via, Registry, {AlchemyCore.Registry, {__MODULE__, key}}},
      poll_interval_ms: 100,
      lease_ms: 8_000,
      receiver_timeout_ms: 6_000,
      receiver: {BlockingReceiver, self()}
    ]
  end

  defp refute_until_lease_near_expiry(id) do
    assert %{rows: [["leased", remaining_ms]]} =
             Repo.query!(
               "SELECT state, GREATEST(0, (extract(epoch FROM (lease_expires_at - clock_timestamp())) * 1000)::bigint) FROM notifier_messages WHERE id = $1",
               [id]
             )

    assert remaining_ms > 1_500
    refute_receive {:claimed, _worker, %{id: ^id}}, remaining_ms - 1_500
  end
end
