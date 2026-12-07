defmodule AlchemyCore.TickSchedulerOverrunTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EventBusHelpers, as: Helpers
  alias AlchemyCore.TestTickClock
  alias AlchemyCore.TickSchedulerHelpers, as: Sched

  @skipped [:alchemy, :tick_scheduler, :tick, :skipped]
  @failed [:alchemy, :tick_scheduler, :system, :failed]

  setup do
    Sched.attach_telemetry()
    :ok
  end

  test "S4 a handler blocked past three intervals is skipped, not queued or re-invoked" do
    ctx = Sched.start_scheduler(interval_ms: 100, dispatch_timeout_ms: 30_000)
    scheduler = ctx.scheduler
    slow = Helpers.unique(:slow)
    healthy = Helpers.unique(:healthy)
    barrier = Helpers.start_barrier()
    active = :atomics.new(1, [])

    assert {:ok, ^slow} =
             Sched.subscribe_system(
               ctx,
               Sched.system_spec(slow, %{pid: self(), tag: slow, barrier: barrier, active: active})
             )

    assert {:ok, ^healthy} =
             Sched.subscribe_system(ctx, Sched.system_spec(healthy, %{pid: self(), tag: healthy}))

    bound = 3 + 2 * 2

    Sched.tick(ctx)
    assert_receive {:tick, ^slow, 1, _}, 5_000
    assert_receive {:tick, ^healthy, 1, _}, 5_000
    Sched.await_completion(ctx, healthy, 1)

    # Four more intervals while the slow handler is still blocked.
    for n <- 2..5 do
      Sched.tick(ctx)

      assert_receive {:tick_telemetry, ^scheduler, @skipped, %{count: 1},
                      %{system_id: ^slow, tick_number: ^n, shard: :default, reason: :busy}},
                     5_000

      assert_receive {:tick, ^healthy, ^n, _}, 5_000
      Sched.await_completion(ctx, healthy, n)

      assert Sched.mailbox_len(scheduler) <= bound
      assert length(TestTickClock.pending(ctx.clock, scheduler)) <= 1 + 2
      assert Process.alive?(scheduler)
    end

    refute_received {:tick, ^slow, _, _}
    refute_received {:overlap, ^slow}

    Helpers.release(barrier)
    lag = Sched.await_completion(ctx, slow, 1)
    assert is_integer(lag) and lag >= 4 * ctx.interval

    # The next eligible tick is the next opportunity; missed ticks never replay.
    Sched.tick(ctx)
    assert_receive {:tick, ^slow, 6, event}, 5_000
    assert event.payload.number == 6
    Sched.await_completion(ctx, slow, 6)
    Sched.await_completion(ctx, healthy, 6)

    Sched.tick(ctx)
    assert_receive {:tick, ^slow, 7, _}, 5_000
    Sched.await_completion(ctx, slow, 7)

    assert Sched.drain_ticks(slow) == []
    refute_received {:overlap, ^slow}
  end

  test "S4 only eligible divisor ticks count as skipped while busy" do
    ctx = Sched.start_scheduler(interval_ms: 100, dispatch_timeout_ms: 30_000)
    scheduler = ctx.scheduler
    id = Helpers.unique(:slow_even)
    barrier = Helpers.start_barrier()

    assert {:ok, ^id} =
             Sched.subscribe_system(
               ctx,
               Sched.system_spec(id, %{pid: self(), tag: id, barrier: barrier}, divisor: 2)
             )

    Sched.tick(ctx)
    Sched.tick(ctx)
    assert_receive {:tick, ^id, 2, _}, 5_000

    for _n <- 3..8, do: Sched.tick(ctx)

    skipped =
      for n <- [4, 6, 8] do
        assert_receive {:tick_telemetry, ^scheduler, @skipped, %{count: count},
                        %{system_id: ^id, tick_number: ^n, reason: :busy}},
                       5_000

        count
      end

    assert Enum.sum(skipped) == 3

    assert Sched.drain_system_events(@skipped, id) == []

    Helpers.release(barrier)
    Sched.await_completion(ctx, id, 2)

    Sched.tick(ctx)
    refute_received {:tick, ^id, 9, _}
    Sched.tick(ctx)
    assert_receive {:tick, ^id, 10, _}, 5_000
    assert Sched.drain_ticks(id) == []
  end

  test "S4 a dispatch past dispatch_timeout_ms tears down its route before the system is idle" do
    ctx = Sched.start_scheduler(interval_ms: 100, dispatch_timeout_ms: 300)
    scheduler = ctx.scheduler
    id = Helpers.unique(:timed_out)
    barrier = Helpers.start_barrier()

    assert {:ok, ^id} =
             Sched.subscribe_system(
               ctx,
               Sched.system_spec(id, %{pid: self(), tag: id, barrier: barrier})
             )

    Sched.tick(ctx)
    assert_receive {:tick, ^id, 1, _}, 5_000
    route_worker = blocked_route_worker(id)
    route_ref = Process.monitor(route_worker)

    for n <- 2..4 do
      Sched.tick(ctx)

      # Still inside dispatch_timeout_ms, so the dispatch task is running.
      assert_receive {:tick_telemetry, ^scheduler, @skipped, %{count: 1},
                      %{system_id: ^id, tick_number: ^n, reason: :busy}},
                     5_000

      assert Sched.mailbox_len(scheduler) <= 3 + 2
    end

    assert_receive {:tick_telemetry, _pid, @failed, %{count: 1},
                    %{system_id: ^id, tick_number: 1, reason: :timeout}},
                   5_000

    Sched.await_completion(ctx, id, 1)

    # The scheduler only clears busy after the route holding the stale
    # dispatch is gone, so the blocked handler is already dead here.
    assert_received {:DOWN, ^route_ref, :process, ^route_worker, _reason}
    assert Process.alive?(scheduler)

    Helpers.release(barrier)
    Sched.tick(ctx)
    assert_receive {:tick, ^id, 5, event}, 5_000
    assert event.payload.number == 5
    Sched.await_completion(ctx, id, 5)

    Sched.tick(ctx)
    assert_receive {:tick, ^id, 6, _}, 5_000
    Sched.await_completion(ctx, id, 6)

    assert Sched.drain_ticks(id) == []
  end

  test "an abnormal dispatch task exit cleans up the route before the system resumes" do
    ctx = Sched.start_scheduler(interval_ms: 100, dispatch_timeout_ms: 30_000)
    scheduler = ctx.scheduler
    id = Helpers.unique(:killed_task)
    barrier = Helpers.start_barrier()

    assert {:ok, ^id} =
             Sched.subscribe_system(
               ctx,
               Sched.system_spec(id, %{pid: self(), tag: id, barrier: barrier})
             )

    Sched.tick(ctx)
    assert_receive {:tick, ^id, 1, _}, 5_000
    route_worker = blocked_route_worker(id)
    route_ref = Process.monitor(route_worker)

    assert [task] = Sched.dispatch_tasks(scheduler)
    Process.exit(task, :kill)

    assert_receive {:DOWN, ^route_ref, :process, ^route_worker, _reason}, 5_000
    assert length(Sched.dispatch_tasks(scheduler)) <= 1

    # Cleanup has started (the route is gone), so each eligible tick either
    # skips as :cleanup_pending or delivers. The first delivery must be a
    # fresh tick, never a replay of tick 1.
    delivered = tick_until_resumed(ctx, id, 2..20)

    assert delivered >= 2
    assert Process.alive?(scheduler)
    Helpers.release(barrier)
    Sched.await_completion(ctx, id, delivered)
    assert Sched.drain_ticks(id) == []
  end

  test "a failed route teardown keeps the system busy until a retried cleanup succeeds" do
    ctx = Sched.start_scheduler(interval_ms: 100, dispatch_timeout_ms: 30_000)
    scheduler = ctx.scheduler
    id = Helpers.unique(:failed_teardown)
    barrier = Helpers.start_barrier()

    assert {:ok, ^id} =
             Sched.subscribe_system(
               ctx,
               Sched.system_spec(id, %{pid: self(), tag: id, barrier: barrier})
             )

    Sched.tick(ctx)
    assert_receive {:tick, ^id, 1, _}, 5_000
    route_worker = blocked_route_worker(id)
    route_ref = Process.monitor(route_worker)
    assert [task] = Sched.dispatch_tasks(scheduler)

    # Test-only seam: with the route supervisor's name unregistered,
    # EventBus.stop_route/1 exits with :noproc, so every cleanup attempt
    # reports {:teardown_failed, reason}.
    route_supervisor = hide_route_supervisor()
    dispatch_supervisor = Process.whereis(AlchemyCore.TickScheduler.DispatchSupervisor)
    :erlang.trace(dispatch_supervisor, true, [:procs])
    on_exit(fn -> :erlang.trace(dispatch_supervisor, false, [:procs]) end)

    Process.exit(task, :kill)

    # The scheduler starts a cleanup task; wait for it to run and fail.
    cleanup = await_spawned(dispatch_supervisor, task)
    cleanup_ref = Process.monitor(cleanup)
    assert_receive {:DOWN, ^cleanup_ref, :process, ^cleanup, _reason}, 5_000
    :erlang.trace(dispatch_supervisor, false, [:procs])

    # Teardown failed: the stale route survives and the system stays busy,
    # with at most one cleanup task or one retry timer for it.
    assert Process.alive?(route_worker)
    assert Process.alive?(scheduler)

    # Each tick also fires the virtual cleanup retry timer (plan §2:
    # monotonic_ms + interval_ms), whose cleanup fails again while hidden.
    for n <- 2..4 do
      assert Sched.tick_outcome(ctx, id, n) == {:skipped, :cleanup_pending}
      assert Process.alive?(route_worker)
      assert length(Sched.dispatch_tasks(scheduler)) <= 1
      assert length(TestTickClock.pending(ctx.clock, scheduler)) <= 2
      assert Sched.mailbox_len(scheduler) <= 3 + 2
    end

    restore_route_supervisor(route_supervisor)

    # Virtual advances fire the pending retry; its cleanup task now tears the
    # stale route down. Until busy clears, ticks skip as :cleanup_pending;
    # then a fresh tick is delivered.
    resumed = tick_until_resumed(ctx, id, 5..25)
    assert resumed >= 5

    # Busy cleared only after the retried cleanup tore the stale route down.
    assert_received {:DOWN, ^route_ref, :process, ^route_worker, _reason}

    Helpers.release(barrier)
    Sched.await_completion(ctx, id, resumed)
    assert Sched.drain_ticks(id) == []
    assert Process.alive?(scheduler)
  end

  # Ticks (bounded) until `id` receives a fresh tick, which may still block
  # on its barrier; every withheld tick must be :cleanup_pending. Returns the
  # delivered tick number.
  defp tick_until_resumed(%{scheduler: scheduler} = ctx, id, range) do
    Enum.find_value(range, fn n ->
      Sched.tick(ctx)

      receive do
        {:tick, ^id, ^n, _event} ->
          n

        {:tick_telemetry, ^scheduler, @skipped, %{count: 1},
         %{system_id: ^id, tick_number: ^n, reason: reason}} ->
          assert reason == :cleanup_pending
          tasks = Sched.dispatch_tasks(scheduler)
          assert length(tasks) <= 1
          assert length(TestTickClock.pending(ctx.clock, scheduler)) <= 2

          # Let a running cleanup task finish before the next advance; its
          # report reaches the scheduler before the next timer message.
          for task <- tasks do
            ref = Process.monitor(task)
            assert_receive {:DOWN, ^ref, :process, ^task, _reason}, 5_000
          end

          nil
      after
        5_000 -> flunk("tick #{n} was neither delivered nor reported skipped")
      end
    end) || flunk("#{inspect(id)} never resumed after cleanup")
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

  # The first process the traced dispatch supervisor spawns after `killed`.
  defp await_spawned(supervisor, killed) do
    receive do
      {:trace, ^supervisor, :spawn, ^killed, _mfa} -> await_spawned(supervisor, killed)
      {:trace, ^supervisor, :spawn, pid, _mfa} -> pid
    after
      5_000 -> flunk("the scheduler never started a cleanup task")
    end
  end

  defp blocked_route_worker(id) do
    case AlchemyCore.EventBus.Route.whereis({:target, {:scheduled_system, id}}) do
      pid when is_pid(pid) -> pid
      nil -> flunk("no route worker for scheduled system #{inspect(id)}")
    end
  end
end
