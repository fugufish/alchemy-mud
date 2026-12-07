defmodule AlchemyCore.TickSchedulerTelemetryTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EventBusHelpers, as: Helpers
  alias AlchemyCore.TickSchedulerHelpers, as: Sched

  @duration [:alchemy, :tick_scheduler, :tick, :duration]
  @lag [:alchemy, :tick_scheduler, :tick, :lag]
  @skipped [:alchemy, :tick_scheduler, :tick, :skipped]
  @failed [:alchemy, :tick_scheduler, :system, :failed]

  setup do
    Sched.attach_telemetry()
    :ok
  end

  test "S10 normal ticks emit one duration and one zero-lag wakeup measurement each" do
    ctx = Sched.start_scheduler(interval_ms: 100)
    scheduler = ctx.scheduler
    id = Helpers.unique(:normal)

    assert {:ok, ^id} =
             Sched.subscribe_system(ctx, Sched.system_spec(id, %{pid: self(), tag: id}))

    for n <- 1..5 do
      Sched.tick(ctx)
      Sched.await_completion(ctx, id, n)

      assert_receive {:tick_telemetry, ^scheduler, @duration, %{duration_ms: duration},
                      %{shard: :default, tick_number: ^n} = meta}

      assert is_integer(duration) and duration >= 0
      refute Map.has_key?(meta, :system_id)

      assert {%{lag_ms: 0}, %{shard: :default}} = Sched.await_wakeup(scheduler, @lag, n)

      refute_received {:tick_telemetry, ^scheduler, @duration, _, %{tick_number: ^n}}
    end

    refute_received {:tick_telemetry, ^scheduler, @skipped, _, _}
    refute_received {:tick_telemetry, _pid, @failed, _, %{system_id: ^id}}
  end

  test "S10 a slow system reports skipped deliveries and its completion lag" do
    ctx = Sched.start_scheduler(interval_ms: 100, dispatch_timeout_ms: 30_000)
    scheduler = ctx.scheduler
    id = Helpers.unique(:slow)
    barrier = Helpers.start_barrier()

    assert {:ok, ^id} =
             Sched.subscribe_system(
               ctx,
               Sched.system_spec(id, %{pid: self(), tag: id, barrier: barrier})
             )

    Sched.tick(ctx)
    assert_receive {:tick, ^id, 1, _}, 5_000

    for _n <- 2..5, do: Sched.tick(ctx)

    skipped =
      for n <- 2..5 do
        assert_receive {:tick_telemetry, ^scheduler, @skipped, %{count: count},
                        %{shard: :default, system_id: ^id, tick_number: ^n, reason: :busy}},
                       5_000

        count
      end

    assert Enum.sum(skipped) == 4

    # Duration telemetry still fires on every wakeup while the system is busy.
    for n <- 1..5 do
      assert_receive {:tick_telemetry, ^scheduler, @duration, %{duration_ms: d},
                      %{tick_number: ^n}}

      assert is_integer(d) and d >= 0
    end

    Helpers.release(barrier)

    assert_receive {:tick_telemetry, ^scheduler, @lag, %{lag_ms: lag},
                    %{shard: :default, system_id: ^id, tick_number: 1}},
                   5_000

    assert is_integer(lag) and lag >= 4 * ctx.interval
  end

  test "S10 a crashing system reports failure and completion lag under the same names" do
    ctx = Sched.start_scheduler(interval_ms: 100)
    scheduler = ctx.scheduler
    id = Helpers.unique(:crashing)

    assert {:ok, ^id} =
             Sched.subscribe_system(
               ctx,
               Sched.system_spec(id, %{pid: self(), tag: id, crash_on: [2]})
             )

    for n <- 1..3 do
      Sched.tick(ctx)
      lag = Sched.await_completion(ctx, id, n)
      assert is_integer(lag) and lag >= 0

      assert_receive {:tick_telemetry, ^scheduler, @duration, %{duration_ms: d},
                      %{shard: :default, tick_number: ^n}}

      assert is_integer(d) and d >= 0
    end

    assert_receive {:tick_telemetry, _pid, @failed, %{count: 1},
                    %{system_id: ^id, tick_number: 2, reason: reason}}

    refute is_nil(reason)

    assert Sched.drain_system_events(@failed, id) == []

    refute_received {:tick_telemetry, ^scheduler, @skipped, _, %{system_id: ^id}}
  end

  test "S10 a nonmatching divisor emits no skipped event" do
    ctx = Sched.start_scheduler(interval_ms: 100)
    scheduler = ctx.scheduler
    id = Helpers.unique(:every_fifth)

    assert {:ok, ^id} =
             Sched.subscribe_system(
               ctx,
               Sched.system_spec(id, %{pid: self(), tag: id}, divisor: 5)
             )

    for _n <- 1..4, do: Sched.tick(ctx)
    Sched.tick(ctx)
    Sched.await_completion(ctx, id, 5)

    refute_received {:tick_telemetry, ^scheduler, @skipped, _, _}
    assert Sched.drain_ticks(id) == [5]
  end
end
