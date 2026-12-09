defmodule AlchemyCore.TickSchedulerBusRestartTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EventBus.Subscriptions
  alias AlchemyCore.EventBusHelpers, as: Helpers
  alias AlchemyCore.TickSchedulerHelpers, as: Sched

  @failed [:alchemy, :tick_scheduler, :system, :failed]

  setup do
    Sched.attach_telemetry()
    %{name: Helpers.unique(:tick_scheduler_ns)}
  end

  test "runtime systems are re-subscribed after EventBus.Subscriptions restarts", %{name: name} do
    ctx = Sched.start_scheduler(interval_ms: 100, name: name)
    id = Helpers.unique(:runtime)
    bus_id = Sched.bus_id(name, id)

    assert {:ok, ^id} =
             Sched.subscribe_system(ctx, Sched.system_spec(id, %{pid: self(), tag: id}))

    Helpers.on_exit_unsubscribe(bus_id)
    assert bus_id in sync_ids()

    Sched.tick(ctx)
    assert_receive {:tick, ^id, 1, _}, 5_000
    Sched.await_completion(ctx, id, 1)

    old = Process.whereis(Subscriptions)
    ref = Process.monitor(old)
    Process.exit(old, :kill)
    assert_receive {:DOWN, ^ref, :process, ^old, :killed}, 5_000
    new = await_registered(Subscriptions, old)
    plugin_ids = plugin_owned_ids()

    first = tick_until_delivered(ctx, id, 2..40)
    assert first >= 2

    # Every later tick is delivered again, in order.
    for n <- (first + 1)..(first + 3) do
      Sched.tick(ctx)
      assert_receive {:tick, ^id, ^n, _}, 5_000
      Sched.await_completion(ctx, id, n)
    end

    assert bus_id in sync_ids()
    assert Process.whereis(Subscriptions) == new
    assert plugin_owned_ids() == plugin_ids
    assert Process.alive?(ctx.scheduler)
  end

  test "a missing bus subscription reports :no_subscriber and is reconciled", %{name: name} do
    ctx = Sched.start_scheduler(interval_ms: 100, name: name)
    id = Helpers.unique(:dropped)
    bus_id = Sched.bus_id(name, id)

    assert {:ok, ^id} =
             Sched.subscribe_system(ctx, Sched.system_spec(id, %{pid: self(), tag: id}))

    Helpers.on_exit_unsubscribe(bus_id)

    Sched.tick(ctx)
    assert_receive {:tick, ^id, 1, _}, 5_000
    Sched.await_completion(ctx, id, 1)

    plugin_ids = plugin_owned_ids()
    assert :ok = Helpers.unsubscribe_if_exported(bus_id)

    Sched.tick(ctx)
    Sched.await_completion(ctx, id, 2)

    assert_receive {:tick_telemetry, _pid, @failed, %{count: 1},
                    %{system_id: ^id, tick_number: 2, reason: :no_subscriber}}

    refute_received {:tick, ^id, 2, _}

    first = tick_until_delivered(ctx, id, 3..40)
    assert first >= 3
    assert bus_id in sync_ids()
    assert plugin_owned_ids() == plugin_ids
  end

  test "an orphaned namespaced bus id is replaced, not trusted", %{name: name} do
    # A subscription left behind under the id a scheduler in this namespace
    # will use, as after a previous incarnation died.
    id = Helpers.unique(:orphaned)
    bus_id = Sched.bus_id(name, id)
    test_pid = self()

    assert {:ok, ^bus_id} =
             Helpers.subscribe(%{
               id: bus_id,
               filter: %{type: :system_tick, target: {:scheduled_system, id}},
               mode: :sync,
               handler: fn event ->
                 send(test_pid, {:orphan, event.payload.number})
                 :ok
               end
             })

    Helpers.on_exit_unsubscribe(bus_id)

    ctx = Sched.start_scheduler(interval_ms: 100, name: name)

    assert {:ok, ^id} =
             Sched.subscribe_system(ctx, Sched.system_spec(id, %{pid: self(), tag: id}))

    for n <- 1..3 do
      Sched.tick(ctx)
      assert_receive {:tick, ^id, ^n, _}, 5_000
      Sched.await_completion(ctx, id, n)
    end

    refute_received {:orphan, _}
    assert Enum.count(sync_ids(), &(&1 == bus_id)) == 1
  end

  # While bus subscriptions reconcile, the scheduler withholds the system's
  # ticks with reason :reconciling, or a dispatch that finds no handler
  # completes as a failure; loop until one is delivered. Each tick first
  # waits for any in-flight reconcile to finish, so the range is only a
  # safety cap, not the synchronization.
  defp tick_until_delivered(ctx, id, range) do
    Enum.find_value(range, fn n ->
      Sched.await_settled(ctx, id)

      case Sched.tick_outcome(ctx, id, n) do
        :delivered ->
          n

        {:skipped, reason} ->
          assert reason == :reconciling
          nil

        :failed ->
          nil
      end
    end) || flunk("system #{inspect(id)} never received a tick after the bus outage")
  end

  defp sync_ids, do: Enum.map(Subscriptions.snapshot().sync, & &1.id)

  defp plugin_owned_ids do
    %{sync: sync, async: async} = Subscriptions.snapshot()
    for %{owner: owner, id: id} <- sync ++ async, not is_nil(owner), do: id
  end

  defp await_registered(name, old, attempts \\ 500)
  defp await_registered(name, _old, 0), do: flunk("#{inspect(name)} was not restarted")

  defp await_registered(name, old, attempts) do
    case Process.whereis(name) do
      pid when is_pid(pid) and pid != old ->
        pid

      _ ->
        Process.sleep(10)
        await_registered(name, old, attempts - 1)
    end
  end
end
