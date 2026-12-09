defmodule AlchemyCore.TickSchedulerCrashIsolationTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EventBusHelpers, as: Helpers
  alias AlchemyCore.TickSchedulerHelpers, as: Sched

  @failed [:alchemy, :tick_scheduler, :system, :failed]

  setup do
    Sched.attach_telemetry()
    :ok
  end

  test "S6 a raising system does not stop the scheduler or other systems" do
    ctx = Sched.start_scheduler(interval_ms: 100)
    scheduler = ctx.scheduler
    crashing = Helpers.unique(:crashing)
    healthy = Helpers.unique(:healthy)

    assert {:ok, ^crashing} =
             Sched.subscribe_system(
               ctx,
               Sched.system_spec(crashing, %{pid: self(), tag: crashing, crash_on: [3]})
             )

    assert {:ok, ^healthy} =
             Sched.subscribe_system(ctx, Sched.system_spec(healthy, %{pid: self(), tag: healthy}))

    for n <- 1..8 do
      assert Sched.tick(ctx) == ctx.t0 + (n + 1) * ctx.interval

      assert_receive {:tick, ^healthy, ^n, event}, 5_000
      assert event.payload.scheduled_at_ms == ctx.t0 + n * ctx.interval
      assert_receive {:tick, ^crashing, ^n, _}, 5_000
      Sched.await_completion(ctx, healthy, n)
      Sched.await_completion(ctx, crashing, n)
      assert Process.alive?(scheduler)
    end

    assert_receive {:tick_telemetry, _pid, @failed, %{count: 1},
                    %{system_id: ^crashing, tick_number: 3, reason: _reason}}

    refute_received {:tick_telemetry, _pid, @failed, _, %{system_id: ^healthy}}

    assert Sched.drain_system_events(@failed, crashing) == []

    assert Sched.drain_ticks(healthy) == []
    assert Sched.drain_ticks(crashing) == []
  end

  test "S6 a system that kills its route worker is isolated too" do
    ctx = Sched.start_scheduler(interval_ms: 100)
    scheduler = ctx.scheduler
    killer = Helpers.unique(:killer)
    healthy = Helpers.unique(:healthy)
    test_pid = self()

    # A runtime handler that takes its own route worker down on tick 2.
    killer_handler = fn event ->
      send(test_pid, {:tick, killer, event.payload.number, event})
      if event.payload.number == 2, do: Process.exit(self(), :kill)
      :ok
    end

    assert {:ok, ^killer} =
             Sched.subscribe_system(ctx, %{
               id: killer,
               module: AlchemyCore.TickSchedulerCrashIsolationTest.Killer,
               config: killer_handler
             })

    assert {:ok, ^healthy} =
             Sched.subscribe_system(ctx, Sched.system_spec(healthy, %{pid: self(), tag: healthy}))

    for n <- 1..5 do
      Sched.tick(ctx)
      assert_receive {:tick, ^healthy, ^n, _}, 5_000
      Sched.await_completion(ctx, healthy, n)
      assert_receive {:tick, ^killer, ^n, _}, 5_000
      Sched.await_completion(ctx, killer, n)
    end

    assert_receive {:tick_telemetry, _pid, @failed, %{count: 1},
                    %{system_id: ^killer, tick_number: 2}}

    refute_received {:tick_telemetry, _pid, @failed, _, %{system_id: ^healthy}}

    assert Sched.drain_system_events(@failed, killer) == []

    assert Process.alive?(scheduler)
  end

  test "S6 the registered application scheduler survives a crashing system" do
    scheduler = Process.whereis(AlchemyCore.TickScheduler)
    assert is_pid(scheduler)
    id = Helpers.unique(:registered_crash)

    assert {:ok, ^id} =
             apply(AlchemyCore.TickScheduler, :subscribe_system, [
               Sched.system_spec(id, %{pid: self(), tag: id, crash_on: :all})
             ])

    on_exit(fn ->
      if function_exported?(AlchemyCore.TickScheduler, :unsubscribe_system, 1),
        do: apply(AlchemyCore.TickScheduler, :unsubscribe_system, [id])
    end)

    # The application scheduler runs on the real clock.
    for _ <- 1..3, do: assert_receive({:tick, ^id, _n, _}, 5_000)

    assert_receive {:tick_telemetry, _pid, @failed, %{count: 1}, %{system_id: ^id}}, 5_000
    assert Process.whereis(AlchemyCore.TickScheduler) == scheduler
  end

  defmodule Killer do
    @moduledoc false
    def handle_event(event, fun) when is_function(fun, 1), do: fun.(event)
  end
end
