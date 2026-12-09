defmodule AlchemyCalendar.WorldClockTest do
  use ExUnit.Case, async: false

  @moduletag :capture_log

  import ExUnit.CaptureLog
  import WorldClockFixtures

  @day_seconds 86_400

  setup do
    :ok = checkout_shared!()
    {:ok, clock: fake_clock()}
  end

  defp rate_and_paused(view), do: {view.rate, view.paused}

  test "restores the saved anchor across worker restart and ignores core tick resets", %{
    clock: clock
  } do
    create_revision!("w-persist")
    start_clocks!(clock)
    t0 = utc(clock)

    view = view!(clock(:start_world, ["w-persist", 1, [rate: {2, 1}]]))
    assert view.instant == 0
    assert view.revision == 1
    assert rate_and_paused(view) == {{2, 1}, false}

    row = clock_row("w-persist")
    assert row.instant_minutes == 0
    assert {row.remainder_numerator, row.remainder_denominator} == {0, 1}
    assert same_instant?(row.anchor_utc, t0)
    assert row.revision == 1
    assert row.epoch_year == 1
    assert {row.rate_numerator, row.rate_denominator} == {2, 1}
    assert row.paused == false
    assert %DateTime{} = get_revision("w-persist", 1).used_at

    advance_monotonic(clock, 1_750)
    assert now!("w-persist").instant == 3

    # The checkpoint folds 3.5 game minutes at the current rate and anchors
    # to the injected UTC source.
    advance_utc(clock, 1_750)
    checkpoint!("w-persist")
    row = clock_row("w-persist")
    assert row.instant_minutes == 3
    assert {row.remainder_numerator, row.remainder_denominator} == {1, 2}
    assert same_instant?(row.anchor_utc, utc(clock))

    # The new baseline carries the half minute: 0.5 + 250 ms * 2 = one minute.
    advance_monotonic(clock, 250)
    assert now!("w-persist").instant == 4

    {old_scheduler, new_scheduler} = restart_tick_scheduler!()
    assert is_pid(new_scheduler) and new_scheduler != old_scheduler
    assert now!("w-persist").instant == 4

    checkpoint_anchor = row.anchor_utc
    stop_clocks!()
    advance_utc(clock, -3_600_000)
    start_clocks!(clock)

    # Restore is lazy: no row is touched until the world is used.
    assert same_instant?(clock_row("w-persist").anchor_utc, checkpoint_anchor)

    restored = now!("w-persist")
    assert restored.instant == 3
    assert restored.revision == 1
    assert rate_and_paused(restored) == {{2, 1}, false}

    row = clock_row("w-persist")
    assert row.instant_minutes == 3
    assert {row.remainder_numerator, row.remainder_denominator} == {1, 2}
    assert same_instant?(row.anchor_utc, utc(clock))

    restart_tick_scheduler!()
    assert now!("w-persist").instant == 3
    advance_monotonic(clock, 250)
    assert now!("w-persist").instant == 4
  end

  test "freezes game time across a restart regardless of elapsed UTC", %{clock: clock} do
    create_revision!("w-freeze-run")
    create_revision!("w-freeze-paused")
    start_clocks!(clock)
    # This explicit rate isolates restart behavior; it is not the default.
    view!(clock(:start_world, ["w-freeze-run", 1, [rate: {1, 1}]]))
    view!(clock(:start_world, ["w-freeze-paused", 1, [rate: {1, 1}]]))

    advance_monotonic(clock, 1_500)
    checkpoint!("w-freeze-run")
    checkpoint!("w-freeze-paused")

    assert {clock_row("w-freeze-run").remainder_numerator,
            clock_row("w-freeze-run").remainder_denominator} == {1, 2}

    assert view!(clock(:pause, ["w-freeze-paused"])).paused
    advance_monotonic(clock, 2_000)
    assert now!("w-freeze-run").instant == 3

    stop_clocks!()
    advance_utc(clock, 600_500)
    advance_monotonic(clock, 9_000_000)
    start_clocks!(clock)
    observed_utc = utc(clock)

    running = now!("w-freeze-run")
    paused = now!("w-freeze-paused")
    assert {running.instant, running.paused} == {1, false}
    assert {paused.instant, paused.paused} == {1, true}

    for world_id <- ["w-freeze-run", "w-freeze-paused"] do
      row = clock_row(world_id)
      assert row.instant_minutes == 1
      assert {row.remainder_numerator, row.remainder_denominator} == {1, 2}
      assert same_instant?(row.anchor_utc, observed_utc)
    end

    stop_clocks!()
    advance_utc(clock, (@day_seconds + 1) * 1_000)
    start_clocks!(clock)
    assert %{instant: 1, paused: true} = now!("w-freeze-paused")
    row = clock_row("w-freeze-paused")

    assert {row.instant_minutes, row.remainder_numerator, row.remainder_denominator} ==
             {1, 1, 2}

    assert same_instant?(row.anchor_utc, utc(clock))
  end

  test "uses monotonic elapsed time across delayed and skipped scheduler ticks without moving backward",
       %{clock: clock} do
    create_revision!("w-ticks")
    start_clocks!(clock)
    view!(clock(:start_world, ["w-ticks", 1]))

    steps = [1, 14_999, 0, 15_000, 7_500, 7_500, 30_000, 0, 1, 45_000, 60_000]
    scheduler = Process.whereis(AlchemyCore.TickScheduler)

    run = fn start ->
      Enum.map_reduce(steps, start, fn step, total ->
        advance_monotonic(clock, step)
        total = total + step
        {{now!("w-ticks").instant, div(total, 15_000)}, total}
      end)
    end

    # Delay every tick by suspending the scheduler while time advances.
    :ok = :sys.suspend(scheduler)

    {delayed, total} =
      try do
        run.(0)
      after
        :sys.resume(scheduler)
      end

    for {actual, expected} <- delayed, do: assert(actual == expected)

    {instants, _} = Enum.unzip(delayed)
    assert instants == Enum.sort(instants)

    # Tick delivery resumes and catches up (skipping missed slots); the clock
    # only follows its own monotonic source.
    restart_tick_scheduler!()
    assert now!("w-ticks").instant == div(total, 15_000)

    {running, _} = run.(total)
    {after_resume, _} = Enum.unzip(running)
    assert Enum.all?(after_resume, &(&1 >= div(total, 15_000)))
    assert after_resume == Enum.sort(after_resume)

    for {actual, expected} <- running, do: assert(actual == expected)

    advance_utc(clock, 3_600_000)
    assert now!("w-ticks").instant == div(total + Enum.sum(steps), 15_000)
    advance_monotonic(clock, 15_000)
    assert now!("w-ticks").instant == div(total + Enum.sum(steps), 15_000) + 1
  end

  test "returns game instant and structured calendar view at the configured epoch", %{
    clock: clock
  } do
    create_revision!("w-view")
    start_clocks!(clock)

    # This explicit rate preserves the epoch-view arithmetic; it is not the default.
    started = view!(clock(:start_world, ["w-view", 1, [epoch_year: 12, rate: {1, 1}]]))
    assert started.instant == 0
    assert started.moment.year == 12
    assert {started.moment.month, started.moment.day} == {1, 1}
    assert started.moment.day_of_year == 1
    assert started.moment.minute_of_day == 0
    assert started.moment == expected_moment("w-view", 1, 0, 12)

    advance_monotonic(clock, 98_000)

    via_calendar = view!(apply(AlchemyCalendar, :now, ["w-view"]))
    via_clock = now!("w-view")
    assert via_calendar == via_clock

    assert via_clock.instant == 98
    assert via_clock.revision == 1
    assert via_clock.moment.instant == 98
    assert via_clock.moment.world_id == "w-view"
    assert via_clock.moment.revision == 1
    assert via_clock.moment == expected_moment("w-view", 1, 98, 12)

    for field <- [:year, :month, :month_name, :day, :weekday, :season, :phase] do
      refute is_nil(Map.fetch!(via_clock.moment, field)), "#{field} missing"
    end
  end

  test "returns unknown-world without creating clock state", %{clock: clock} do
    create_revision!("w-calendar-only")
    start_clocks!(clock)
    clocks_before = clock_count()
    revisions_before = revision_rows()

    assert {:error, :unknown_world} = clock(:now, ["w-missing"])
    assert {:error, :unknown_world} = apply(AlchemyCalendar, :now, ["w-missing"])
    # A calendar revision alone does not create a clock or epoch.
    assert {:error, :unknown_world} = clock(:now, ["w-calendar-only"])
    assert {:error, :unknown_world} = clock(:now, ["w-calendar-only"])

    assert clock_count() == clocks_before
    assert clock_row("w-missing") == nil
    assert clock_row("w-calendar-only") == nil
    assert revision_rows() == revisions_before
    assert get_revision("w-missing", 1) == nil
    assert get_revision("w-calendar-only", 1).used_at == nil
  end

  test "clamps offline elapsed to zero on both backward and forward UTC jumps at restart", %{
    clock: clock
  } do
    attach_utc_jump()
    create_revision!("w-backward")
    start_clocks!(clock)
    # This explicit rate preserves the remainder arithmetic; it is not the default.
    view!(clock(:start_world, ["w-backward", 1, [rate: {1, 1}]]))

    advance_monotonic(clock, 2_500)
    advance_utc(clock, 2_500)
    checkpoint!("w-backward")
    assert clock_row("w-backward").instant_minutes == 2

    # Unpersisted running progress beyond the checkpoint.
    advance_monotonic(clock, 10_000)
    assert now!("w-backward").instant == 12

    stop_clocks!()
    advance_utc(clock, -3_602_500)
    start_clocks!(clock)
    backward_utc = utc(clock)

    log = capture_log(fn -> send(self(), {:restored, now!("w-backward")}) end)
    assert_received {:restored, restored}
    assert restored.instant == 2
    assert log =~ "w-backward"

    row = clock_row("w-backward")
    assert row.instant_minutes == 2
    assert {row.remainder_numerator, row.remainder_denominator} == {1, 2}
    assert same_instant?(row.anchor_utc, backward_utc)

    assert_received {:utc_jump, [:alchemy_calendar, :world_clock, :utc_jump], _measurements,
                     metadata}

    assert metadata.world_id == "w-backward"
    assert metadata.direction == :backward
    assert abs(metadata.delta_seconds) in 3_602..3_603
    assert metadata.threshold_seconds == @day_seconds

    # The carried half minute is kept for running reads.
    advance_monotonic(clock, 1_500)
    assert now!("w-backward").instant == 4

    # A checkpoint discards later unpersisted monotonic progress on restart.
    advance_monotonic(clock, 58_500)
    assert now!("w-backward").instant == 62
    checkpoint!("w-backward")
    assert clock_row("w-backward").instant_minutes == 62
    advance_monotonic(clock, 30_000)
    assert now!("w-backward").instant == 92

    stop_clocks!()
    advance_utc(clock, 10_000)
    start_clocks!(clock)

    after_short_utc = now!("w-backward")
    assert after_short_utc.instant == 62
    row = clock_row("w-backward")

    assert {row.instant_minutes, row.remainder_numerator, row.remainder_denominator} ==
             {62, 1, 2}

    assert same_instant?(row.anchor_utc, utc(clock))
    refute_received {:utc_jump, _, _, _}
  end

  test "reports a large forward UTC jump at restart without advancing game time", %{
    clock: clock
  } do
    assert Application.get_env(:alchemy_calendar, :large_forward_utc_seconds) == @day_seconds

    attach_utc_jump()
    create_revision!("w-jump-run")
    create_revision!("w-jump-paused")
    start_clocks!(clock)
    # This explicit rate isolates jump reporting; it is not the default.
    view!(clock(:start_world, ["w-jump-run", 1, [rate: {1, 1}]]))
    view!(clock(:start_world, ["w-jump-paused", 1, [rate: {1, 1}]]))
    advance_monotonic(clock, 1_500)
    checkpoint!("w-jump-run")
    checkpoint!("w-jump-paused")
    assert view!(clock(:pause, ["w-jump-paused"])).paused

    # Exactly the threshold is not "above" it.
    stop_clocks!()
    advance_utc(clock, @day_seconds * 1_000)
    start_clocks!(clock)
    assert now!("w-jump-run").instant == 1
    assert now!("w-jump-paused").instant == 1

    assert {clock_row("w-jump-run").remainder_numerator,
            clock_row("w-jump-run").remainder_denominator} == {1, 2}

    refute_received {:utc_jump, _, _, _}

    jump_seconds = 2 * @day_seconds + 30
    stop_clocks!()
    advance_utc(clock, jump_seconds * 1_000)
    start_clocks!(clock)
    jumped_utc = utc(clock)

    log =
      capture_log(fn ->
        send(self(), {:views, now!("w-jump-run"), now!("w-jump-paused")})
      end)

    assert_received {:views, running, paused}

    assert running.instant == 1
    assert clock_row("w-jump-run").instant_minutes == 1

    assert {clock_row("w-jump-run").remainder_numerator,
            clock_row("w-jump-run").remainder_denominator} == {1, 2}

    assert same_instant?(clock_row("w-jump-run").anchor_utc, jumped_utc)

    # A paused clock does not advance, but its anchor moves and it reports.
    assert paused.instant == 1
    assert paused.paused
    assert clock_row("w-jump-paused").instant_minutes == 1

    assert {clock_row("w-jump-paused").remainder_numerator,
            clock_row("w-jump-paused").remainder_denominator} == {1, 2}

    assert same_instant?(clock_row("w-jump-paused").anchor_utc, jumped_utc)

    assert log =~ "w-jump-run"
    assert log =~ "w-jump-paused"
    refute log =~ "full offline time was applied"

    reports =
      for _ <- 1..2 do
        assert_received {:utc_jump, [:alchemy_calendar, :world_clock, :utc_jump], _, metadata}
        metadata
      end

    assert Enum.sort(Enum.map(reports, & &1.world_id)) == ["w-jump-paused", "w-jump-run"]

    for metadata <- reports do
      assert metadata.direction == :forward
      assert metadata.delta_seconds == jump_seconds
      assert metadata.threshold_seconds == @day_seconds
    end

    refute_received {:utc_jump, _, _, _}

    stop_clocks!()
    advance_utc(clock, 1_000)
    start_clocks!(clock)
    assert now!("w-jump-run").instant == 1
    assert now!("w-jump-paused").instant == 1
    assert same_instant?(clock_row("w-jump-run").anchor_utc, utc(clock))
    assert same_instant?(clock_row("w-jump-paused").anchor_utc, utc(clock))
    refute_received {:utc_jump, _, _, _}
  end

  test "applies the 4x default rate equal to one game day per six real hours", %{
    clock: clock
  } do
    create_revision!("w-four-times", %{hours_per_day: 24, minutes_per_hour: 60})
    start_clocks!(clock)
    view!(clock(:start_world, ["w-four-times", 1]))

    row = clock_row("w-four-times")
    assert {row.rate_numerator, row.rate_denominator} == {1, 15}

    advance_monotonic(clock, 15_000)
    view = now!("w-four-times")
    assert view.instant == 1
    assert view.moment == expected_moment("w-four-times", 1, 1, 1)

    advance_monotonic(clock, 21_600_000 - 15_000)
    view = now!("w-four-times")
    assert view.instant == 1440
    assert view.moment == expected_moment("w-four-times", 1, 1440, 1)

    advance_monotonic(clock, 86_400_000 - 21_600_000)
    view = now!("w-four-times")
    assert view.instant == 5760
    assert view.moment == expected_moment("w-four-times", 1, 5760, 1)
    assert div(view.instant, 1440) == 4
  end

  test "applies default rate and epoch while isolating per-world overrides", %{clock: clock} do
    create_revision!("w-default")
    create_revision!("w-custom")
    start_clocks!(clock)

    default = view!(clock(:start_world, ["w-default", 1]))
    custom = view!(clock(:start_world, ["w-custom", 1, [epoch_year: 250, rate: {3, 2}]]))

    assert default.instant == 0
    assert rate_and_paused(default) == {{1, 15}, false}
    assert default.moment.year == 1
    assert {default.moment.month, default.moment.day} == {1, 1}
    assert default.moment == expected_moment("w-default", 1, 0, 1)

    assert custom.instant == 0
    assert rate_and_paused(custom) == {{3, 2}, false}
    assert custom.moment.year == 250
    assert {custom.moment.month, custom.moment.day} == {1, 1}

    advance_monotonic(clock, 15_000)
    assert now!("w-default").instant == 1
    assert now!("w-custom").instant == 22

    assert now!("w-default").moment == expected_moment("w-default", 1, 1, 1)
    assert now!("w-custom").moment == expected_moment("w-custom", 1, 22, 250)

    default_row = clock_row("w-default")
    custom_row = clock_row("w-custom")

    assert {default_row.epoch_year, default_row.rate_numerator, default_row.rate_denominator} ==
             {1, 1, 15}

    assert {custom_row.epoch_year, custom_row.rate_numerator, custom_row.rate_denominator} ==
             {250, 3, 2}
  end
end
