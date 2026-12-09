defmodule AlchemyCore.TickSchedulerSettleTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EventBus.Subscriptions
  alias AlchemyCore.EventBusHelpers, as: Helpers
  alias AlchemyCore.TickSchedulerHelpers, as: Sched

  @failed [:alchemy, :tick_scheduler, :system, :failed]
  @skipped [:alchemy, :tick_scheduler, :tick, :skipped]

  setup do
    Sched.attach_telemetry()
    :ok
  end

  test "a held reconcile exhausts any tick budget, and await_settled waits it out" do
    name = Helpers.unique(:settle_reconcile)
    ctx = Sched.start_scheduler(interval_ms: 100, name: name)
    scheduler = ctx.scheduler
    id = Helpers.unique(:settle_reconcile_system)
    bus_id = Sched.bus_id(name, id)
    Helpers.on_exit_unsubscribe(bus_id)

    assert {:ok, ^id} =
             Sched.subscribe_system(ctx, Sched.system_spec(id, %{pid: self(), tag: id}))

    Sched.tick(ctx)
    assert_receive {:tick, ^id, 1, _}, 5_000
    Sched.await_completion(ctx, id, 1)

    assert :ok = Helpers.unsubscribe_if_exported(bus_id)
    subscriptions = Process.whereis(Subscriptions)
    :ok = :sys.suspend(subscriptions)
    on_exit(fn -> resume(subscriptions) end)

    try do
      Sched.tick(ctx)
      Sched.await_completion(ctx, id, 2)

      assert_receive {:tick_telemetry, ^scheduler, @failed, %{count: 1},
                      %{system_id: ^id, tick_number: 2, reason: :no_subscriber}}

      for n <- 3..32 do
        assert Sched.tick_outcome(ctx, id, n) == {:skipped, :reconciling}
      end

      assert_raise ExUnit.AssertionError, fn ->
        apply(Sched, :await_settled, [ctx, id, 300])
      end
    after
      resume(subscriptions)
    end

    assert apply(Sched, :await_settled, [ctx, id, 10_000]) == :ok
    assert Sched.tick_outcome(ctx, id, 33) == :delivered
  end

  test "await_settled waits for a killed dispatch's cleanup" do
    ctx = Sched.start_scheduler(interval_ms: 100, dispatch_timeout_ms: 30_000)
    scheduler = ctx.scheduler
    id = Helpers.unique(:settle_killed_task)
    barrier = Helpers.start_barrier()
    on_exit(fn -> Helpers.release(barrier) end)

    assert {:ok, ^id} =
             Sched.subscribe_system(
               ctx,
               Sched.system_spec(id, %{pid: self(), tag: id, barrier: barrier})
             )

    Sched.tick(ctx)
    assert_receive {:tick, ^id, 1, _}, 5_000
    assert [task] = Sched.dispatch_tasks(scheduler)
    Process.exit(task, :kill)

    :ok = apply(Sched, :await_settled, [ctx, id, 5_000])
    assert :sys.get_state(scheduler).systems[id].phase == :idle

    Sched.tick(ctx)
    assert_receive {:tick, ^id, 2, _}, 5_000

    refute_received {:tick_telemetry, ^scheduler, @skipped, _, %{system_id: ^id, tick_number: 2}}

    Helpers.release(barrier)
    Sched.await_completion(ctx, id, 2)
  end

  test "await_settled does not wait on a cleanup retry timer" do
    ctx = Sched.start_scheduler(interval_ms: 100, dispatch_timeout_ms: 30_000)
    scheduler = ctx.scheduler
    id = Helpers.unique(:settle_cleanup_retry)
    barrier = Helpers.start_barrier()
    on_exit(fn -> Helpers.release(barrier) end)

    assert {:ok, ^id} =
             Sched.subscribe_system(
               ctx,
               Sched.system_spec(id, %{pid: self(), tag: id, barrier: barrier})
             )

    Sched.tick(ctx)
    assert_receive {:tick, ^id, 1, _}, 5_000
    assert [task] = Sched.dispatch_tasks(scheduler)
    route_supervisor = hide_route_supervisor()

    try do
      Process.exit(task, :kill)

      :ok = apply(Sched, :await_settled, [ctx, id, 5_000])
      assert match?({:retry, _}, :sys.get_state(scheduler).systems[id].phase)
    after
      restore_route_supervisor(route_supervisor)
    end

    assert Sched.tick_outcome(ctx, id, 2) == {:skipped, :cleanup_pending}
    :ok = apply(Sched, :await_settled, [ctx, id, 5_000])
    Sched.tick(ctx)
    assert_receive {:tick, ^id, 3, _}, 5_000
    Helpers.release(barrier)
    Sched.await_completion(ctx, id, 3)
  end

  test "await_settled covers a Subscriptions restart" do
    name = Helpers.unique(:settle_bus_restart)
    ctx = Sched.start_scheduler(interval_ms: 100, name: name)
    scheduler = ctx.scheduler
    id = Helpers.unique(:settle_restarted_system)
    bus_id = Sched.bus_id(name, id)
    Helpers.on_exit_unsubscribe(bus_id)

    assert {:ok, ^id} =
             Sched.subscribe_system(ctx, Sched.system_spec(id, %{pid: self(), tag: id}))

    Sched.tick(ctx)
    assert_receive {:tick, ^id, 1, _}, 5_000
    Sched.await_completion(ctx, id, 1)

    old = Process.whereis(Subscriptions)
    ref = Process.monitor(old)
    Process.exit(old, :kill)
    assert_receive {:DOWN, ^ref, :process, ^old, :killed}, 5_000
    assert is_pid(await_registered(Subscriptions, old))
    await_bus_down(scheduler, old, System.monotonic_time(:millisecond) + 5_000)

    delivered =
      Enum.find_value(2..3, fn n ->
        :ok = apply(Sched, :await_settled, [ctx, id, 5_000])

        case Sched.tick_outcome(ctx, id, n) do
          :delivered -> n
          {:skipped, :reconciling} -> nil
          other -> flunk("unexpected tick #{n} outcome: #{inspect(other)}")
        end
      end)

    assert delivered in 2..3
    assert bus_id in sync_ids()
  end

  defp sync_ids, do: Enum.map(Subscriptions.snapshot().sync, & &1.id)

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

  defp await_bus_down(scheduler, old, deadline) do
    if :sys.get_state(scheduler).bus_pid == old do
      if System.monotonic_time(:millisecond) >= deadline do
        flunk("scheduler did not consume the Subscriptions DOWN")
      end

      Process.sleep(2)
      await_bus_down(scheduler, old, deadline)
    end
  end

  defp hide_route_supervisor do
    name = AlchemyCore.EventBus.RouteSupervisor
    pid = Process.whereis(name)
    assert is_pid(pid)
    true = Process.unregister(name)
    on_exit(fn -> restore_route_supervisor(pid) end)
    pid
  end

  defp restore_route_supervisor(pid) do
    name = AlchemyCore.EventBus.RouteSupervisor

    if Process.whereis(name) == nil and Process.alive?(pid) do
      Process.register(pid, name)
    end

    :ok
  end

  defp resume(pid) do
    if Process.alive?(pid), do: :sys.resume(pid)
  catch
    _kind, _reason -> :ok
  end
end
