defmodule AlchemyCore.TickSchedulerCadenceTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EventBusHelpers, as: Helpers
  alias AlchemyCore.TestTickClock
  alias AlchemyCore.TickSchedulerHelpers, as: Sched

  @scheduler AlchemyCore.TickScheduler
  @tolerance 0.30
  @ticks 100

  describe "S1 virtual clock" do
    test "100 ticks are contiguous and exactly one interval apart" do
      Sched.attach_telemetry()
      ctx = Sched.start_scheduler(interval_ms: 100)
      id = Helpers.unique(:cadence)

      assert {:ok, ^id} =
               Sched.subscribe_system(ctx, Sched.system_spec(id, %{pid: self(), tag: id}))

      assert ctx.first_deadline == ctx.t0 + 100

      events =
        for n <- 1..@ticks do
          Sched.tick(ctx)
          assert_receive {:tick, ^id, ^n, event}, 5_000
          Sched.await_completion(ctx, id, n)
          event
        end

      assert Enum.map(events, & &1.payload.number) == Enum.to_list(1..@ticks)

      for {event, n} <- Enum.with_index(events, 1) do
        assert event.type == :system_tick
        assert event.schema_version == 1
        assert event.source == {:tick_scheduler, :default}
        assert event.target == {:scheduled_system, id}
        assert event.payload.scheduled_at_ms == ctx.t0 + n * 100
        assert event.payload.game_time_ms == n * 100
      end
    end
  end

  describe "S1 real timer" do
    test "100 ticks arrive contiguously with a mean interval within tolerance" do
      assert_real_cadence(20)
    end
  end

  describe "S9 interval comes from configuration" do
    setup do
      previous = Application.get_env(:alchemy_core, @scheduler)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:alchemy_core, @scheduler, previous),
          else: Application.delete_env(:alchemy_core, @scheduler)
      end)

      :ok
    end

    test "the default configuration sets a 100 ms interval" do
      assert Keyword.get(Application.get_env(:alchemy_core, @scheduler, []), :interval_ms) == 100
    end

    for interval <- [40, 250] do
      test "a scheduler started with configured interval_ms #{interval} ticks at it" do
        Sched.attach_telemetry()
        interval = unquote(interval)
        Application.put_env(:alchemy_core, @scheduler, interval_ms: interval)

        clock = start_supervised!({TestTickClock, []})
        t0 = TestTickClock.now(clock)
        scheduler = Sched.start_scheduler_process(name: nil, clock: {TestTickClock, clock})
        assert TestTickClock.await_armed(clock, scheduler, 0) == t0 + interval

        ctx = %{scheduler: scheduler, clock: clock, interval: interval}
        id = Helpers.unique(:configured)

        assert {:ok, ^id} =
                 Sched.subscribe_system(ctx, Sched.system_spec(id, %{pid: self(), tag: id}))

        for n <- 1..5 do
          assert Sched.tick(ctx) == t0 + (n + 1) * interval
          assert_receive {:tick, ^id, ^n, event}, 5_000
          assert event.payload.scheduled_at_ms == t0 + n * interval
          assert event.payload.game_time_ms == n * interval
          Sched.await_completion(ctx, id, n)
        end
      end
    end

    test "two real-timer starts with different intervals each track their own" do
      Application.put_env(:alchemy_core, @scheduler, interval_ms: 20)
      assert_real_cadence(20, configured: true)
      Application.put_env(:alchemy_core, @scheduler, interval_ms: 50)
      assert_real_cadence(50, configured: true)
    end
  end

  describe "late wakeup" do
    test "missed global deadlines are skipped once, not replayed, and advance game time" do
      Sched.attach_telemetry()
      ctx = Sched.start_scheduler(interval_ms: 100)
      scheduler = ctx.scheduler
      id = Helpers.unique(:late)

      assert {:ok, ^id} =
               Sched.subscribe_system(ctx, Sched.system_spec(id, %{pid: self(), tag: id}))

      # The tick-1 timer wakes 250 ms late: slots at +200 and +300 are missed.
      assert Sched.advance(ctx, 350) == ctx.t0 + 400
      assert [{deadline, _message}] = TestTickClock.pending(ctx.clock, scheduler)
      assert deadline == ctx.t0 + 400

      assert_receive {:tick, ^id, 1, first}, 5_000
      assert first.payload.scheduled_at_ms == ctx.t0 + 100

      assert_receive {:tick_telemetry, ^scheduler, [:alchemy, :tick_scheduler, :tick, :lag],
                      %{lag_ms: 250}, %{tick_number: 1} = lag_meta}

      refute Map.has_key?(lag_meta, :system_id)

      assert_receive {:tick_telemetry, ^scheduler, [:alchemy, :tick_scheduler, :tick, :skipped],
                      %{count: 2}, skip_meta}

      refute Map.has_key?(skip_meta, :system_id)
      Sched.await_completion(ctx, id, 1)

      # Virtual time is now +350; the next slot is +400.
      assert Sched.advance(ctx, 50) == ctx.t0 + 500
      assert_receive {:tick, ^id, 2, second}, 5_000
      assert second.payload.scheduled_at_ms == ctx.t0 + 400
      assert second.payload.game_time_ms == 400
      refute_received {:tick, ^id, 3, _}
    end
  end

  describe "configuration validation" do
    test "a non-positive interval or dispatch timeout is rejected" do
      Process.flag(:trap_exit, true)
      clock = start_supervised!({TestTickClock, []})

      for opts <- [
            [interval_ms: 0],
            [interval_ms: -5],
            [interval_ms: 1.5],
            [interval_ms: 100, dispatch_timeout_ms: 0]
          ] do
        result =
          try do
            apply(@scheduler, :start_link, [
              Keyword.merge([name: nil, clock: {TestTickClock, clock}], opts)
            ])
          rescue
            error in ArgumentError -> {:error, error}
          end

        assert {:error, _reason} = result, "expected #{inspect(opts)} to be rejected"
      end
    end

    test "subscribe_system rejects invalid specs and duplicate ids" do
      ctx = Sched.start_scheduler()
      id = Helpers.unique(:spec)
      spec = Sched.system_spec(id, %{})

      assert {:error, _} = Sched.subscribe_system(ctx, %{spec | module: nil})
      assert {:error, _} = Sched.subscribe_system(ctx, Map.put(spec, :divisor, 0))
      assert {:error, _} = Sched.subscribe_system(ctx, Map.put(spec, :divisor, -1))
      assert {:error, _} = Sched.subscribe_system(ctx, Map.delete(spec, :id))
      assert {:ok, ^id} = Sched.subscribe_system(ctx, spec)
      assert {:error, _} = Sched.subscribe_system(ctx, spec)
      assert :ok = Sched.unsubscribe_system(ctx, id)
      assert {:ok, ^id} = Sched.subscribe_system(ctx, spec)
    end
  end

  # AC1 is about the scheduler's own tick numbers: its wakeups (wakeup lag
  # telemetry, no system_id) must be contiguous with a mean interval within
  # tolerance. Every wakeup must also be accounted for at the system: either
  # delivered, or withheld by the documented skip policy (reason :busy), so
  # none is lost.
  defp assert_real_cadence(interval, opts \\ []) do
    test_pid = self()
    id = Helpers.unique(:real)
    telemetry = Sched.attach_telemetry()

    scheduler_opts =
      if opts[:configured], do: [name: nil], else: [name: nil, interval_ms: interval]

    scheduler = Sched.start_scheduler_process(scheduler_opts)

    assert {:ok, ^id} =
             Sched.subscribe_system(
               scheduler,
               %{
                 id: id,
                 module: AlchemyCore.TestFixtures.TickSystem,
                 config: %{pid: test_pid, tag: id}
               }
             )

    # The window starts after the first delivery, so the system is active
    # for every wakeup in it and each arrival is timed as it happens.
    assert_receive {:tick, ^id, first, _event}, interval * 20

    {wakeups, _last} =
      Enum.map_reduce(1..(@ticks + 1), first, fn _, previous ->
        n = await_next_wakeup(scheduler, previous, interval * 20)
        {{n, System.monotonic_time(:millisecond)}, n}
      end)

    numbers = Enum.map(wakeups, &elem(&1, 0))
    outcomes = Enum.map(numbers, &await_system_outcome(scheduler, id, &1))

    stop_supervised_scheduler(scheduler)
    :telemetry.detach(telemetry)

    assert numbers == Enum.to_list((first + 1)..(first + 1 + @ticks)),
           "scheduler tick numbers were not contiguous: #{inspect(numbers)}"

    assert Enum.all?(outcomes, &(&1 in [:delivered, :busy]))

    {_, first_at} = hd(wakeups)
    {_, last_at} = List.last(wakeups)
    mean = (last_at - first_at) / @ticks

    assert mean >= interval * (1 - @tolerance) and mean <= interval * (1 + @tolerance),
           "mean interval #{mean} ms is outside ±30% of #{interval} ms"
  end

  # The next scheduler wakeup after `previous`, from its wakeup lag event.
  defp await_next_wakeup(scheduler, previous, timeout) do
    receive do
      {:tick_telemetry, ^scheduler, [:alchemy, :tick_scheduler, :tick, :lag], _measurements,
       %{tick_number: n} = metadata}
      when n > previous and not is_map_key(metadata, :system_id) ->
        n
    after
      timeout -> flunk("no scheduler wakeup after tick #{previous}")
    end
  end

  # Tick `n` either reached the system or was skipped because it was busy.
  defp await_system_outcome(scheduler, id, n) do
    receive do
      {:tick, ^id, ^n, _event} ->
        :delivered

      {:tick_telemetry, ^scheduler, [:alchemy, :tick_scheduler, :tick, :skipped], %{count: 1},
       %{system_id: ^id, tick_number: ^n, reason: :busy}} ->
        :busy
    after
      5_000 -> flunk("tick #{n} neither reached #{inspect(id)} nor was skipped as :busy")
    end
  end

  # The scheduler ignores exit signals from processes other than its
  # supervisor, so it is stopped directly.
  defp stop_supervised_scheduler(pid) do
    ref = Process.monitor(pid)
    :ok = GenServer.stop(pid, :shutdown)
    assert_receive {:DOWN, ^ref, :process, ^pid, _}, 5_000
  end
end
