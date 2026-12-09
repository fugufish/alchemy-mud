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

  test "advances offline from UTC anchor and applies per-world rate and epoch", %{clock: clock} do
    create_revision!("w-offline-a")
    create_revision!("w-offline-b")
    start_clocks!(clock)

    view!(clock(:start_world, ["w-offline-a", 1]))
    view!(clock(:start_world, ["w-offline-b", 1, [rate: {1, 2}, epoch_year: 7]]))

    stop_clocks!()
    advance_utc(clock, 600_500)
    # Monotonic time from the stopped process must not count offline.
    advance_monotonic(clock, 9_000_000)
    start_clocks!(clock)
    offline_anchor = utc(clock)

    a = now!("w-offline-a")
    b = now!("w-offline-b")
    assert a.instant == 600
    assert b.instant == 300
    assert rate_and_paused(a) == {{1, 1}, false}
    assert rate_and_paused(b) == {{1, 2}, false}
    assert a.moment == expected_moment("w-offline-a", 1, 600, 1)
    assert b.moment == expected_moment("w-offline-b", 1, 300, 7)

    row_a = clock_row("w-offline-a")
    row_b = clock_row("w-offline-b")
    assert row_a.instant_minutes == 600
    assert {row_a.remainder_numerator, row_a.remainder_denominator} == {1, 2}
    assert same_instant?(row_a.anchor_utc, offline_anchor)
    assert row_b.instant_minutes == 300
    assert {row_b.remainder_numerator, row_b.remainder_denominator} == {1, 4}
    assert same_instant?(row_b.anchor_utc, offline_anchor)
    assert {row_a.epoch_year, row_b.epoch_year} == {1, 7}
    assert {row_b.rate_numerator, row_b.rate_denominator} == {1, 2}

    # Running continues from the restored instant and carried remainder.
    assert now!("w-offline-a").instant == 600
    advance_monotonic(clock, 500)
    assert now!("w-offline-a").instant == 601
    assert now!("w-offline-b").instant == 300
    advance_monotonic(clock, 1_000)
    assert now!("w-offline-b").instant == 301
  end

  test "uses monotonic elapsed time across delayed and skipped scheduler ticks without moving backward",
       %{clock: clock} do
    create_revision!("w-ticks")
    start_clocks!(clock)
    view!(clock(:start_world, ["w-ticks", 1]))

    steps = [1, 999, 0, 4_000, 37, 963, 60_000, 0, 1]
    scheduler = Process.whereis(AlchemyCore.TickScheduler)

    run = fn start ->
      Enum.map_reduce(steps, start, fn step, total ->
        advance_monotonic(clock, step)
        total = total + step
        {{now!("w-ticks").instant, div(total, 1000)}, total}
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
    assert now!("w-ticks").instant == div(total, 1000)

    {running, _} = run.(total)
    {after_resume, _} = Enum.unzip(running)
    assert Enum.all?(after_resume, &(&1 >= div(total, 1000)))
    assert after_resume == Enum.sort(after_resume)

    for {actual, expected} <- running, do: assert(actual == expected)
  end

  test "returns game instant and structured calendar view at the configured epoch", %{
    clock: clock
  } do
    create_revision!("w-view")
    start_clocks!(clock)

    started = view!(clock(:start_world, ["w-view", 1, [epoch_year: 12]]))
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

  test "clamps and reports a backward UTC jump on restart", %{clock: clock} do
    attach_utc_jump()
    create_revision!("w-backward")
    start_clocks!(clock)
    view!(clock(:start_world, ["w-backward", 1]))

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

    # A checkpoint followed by a UTC interval shorter than the monotonic
    # interval that preceded the restart never drops below the checkpoint.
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
    assert after_short_utc.instant >= 62
    assert after_short_utc.instant == 72
    refute_received {:utc_jump, _, _, _}
  end

  test "reports a large forward UTC jump for review", %{clock: clock} do
    assert Application.get_env(:alchemy_calendar, :large_forward_utc_seconds) == @day_seconds

    attach_utc_jump()
    create_revision!("w-jump-run")
    create_revision!("w-jump-paused")
    start_clocks!(clock)
    view!(clock(:start_world, ["w-jump-run", 1]))
    view!(clock(:start_world, ["w-jump-paused", 1]))
    assert view!(clock(:pause, ["w-jump-paused"])).paused

    # Exactly the threshold is not "above" it.
    stop_clocks!()
    advance_utc(clock, @day_seconds * 1_000)
    start_clocks!(clock)
    assert now!("w-jump-run").instant == @day_seconds
    assert now!("w-jump-paused").instant == 0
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

    # The approved policy applies the full offline elapsed time.
    assert running.instant == @day_seconds + jump_seconds
    assert clock_row("w-jump-run").instant_minutes == @day_seconds + jump_seconds
    assert same_instant?(clock_row("w-jump-run").anchor_utc, jumped_utc)

    # A paused clock does not advance, but its anchor moves and it reports.
    assert paused.instant == 0
    assert paused.paused
    assert clock_row("w-jump-paused").instant_minutes == 0
    assert same_instant?(clock_row("w-jump-paused").anchor_utc, jumped_utc)

    assert log =~ "w-jump-run"
    assert log =~ "w-jump-paused"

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
  end

  test "applies default rate and epoch while isolating per-world overrides", %{clock: clock} do
    create_revision!("w-default")
    create_revision!("w-custom")
    start_clocks!(clock)

    default = view!(clock(:start_world, ["w-default", 1]))
    custom = view!(clock(:start_world, ["w-custom", 1, [epoch_year: 250, rate: {3, 2}]]))

    assert default.instant == 0
    assert rate_and_paused(default) == {{1, 1}, false}
    assert default.moment.year == 1
    assert {default.moment.month, default.moment.day} == {1, 1}
    assert default.moment == expected_moment("w-default", 1, 0, 1)

    assert custom.instant == 0
    assert rate_and_paused(custom) == {{3, 2}, false}
    assert custom.moment.year == 250
    assert {custom.moment.month, custom.moment.day} == {1, 1}

    # One real second (1000 monotonic ms) is one game minute by default.
    advance_monotonic(clock, 1_000)
    assert now!("w-default").instant == 1
    assert now!("w-custom").instant == 1

    advance_monotonic(clock, 1_000)
    assert now!("w-default").instant == 2
    assert now!("w-custom").instant == 3

    assert now!("w-default").moment == expected_moment("w-default", 1, 2, 1)
    assert now!("w-custom").moment == expected_moment("w-custom", 1, 3, 250)

    default_row = clock_row("w-default")
    custom_row = clock_row("w-custom")
    assert {default_row.epoch_year, default_row.rate_numerator, default_row.rate_denominator} ==
             {1, 1, 1}

    assert {custom_row.epoch_year, custom_row.rate_numerator, custom_row.rate_denominator} ==
             {250, 3, 2}
  end

  test "uses injected monotonic and UTC sources for running and offline calculations", %{
    clock: clock
  } do
    create_revision!("w-sources")
    start_clocks!(clock)
    view!(clock(:start_world, ["w-sources", 1]))

    # UTC alone does not move a running clock.
    advance_utc(clock, 3_600_000)
    assert now!("w-sources").instant == 0

    advance_monotonic(clock, 5_000)
    assert now!("w-sources").instant == 5

    checkpoint!("w-sources")
    checkpoint_anchor = utc(clock)
    row = clock_row("w-sources")
    assert row.instant_minutes == 5
    assert same_instant?(row.anchor_utc, checkpoint_anchor)

    # Offline, only UTC counts.
    stop_clocks!()
    advance_monotonic(clock, 10_000_000)
    advance_utc(clock, 120_000)
    start_clocks!(clock)

    assert now!("w-sources").instant == 125
    row = clock_row("w-sources")
    assert row.instant_minutes == 125
    assert same_instant?(row.anchor_utc, utc(clock))

    # Running again: UTC is ignored, monotonic counts from the new baseline.
    advance_utc(clock, 600_000)
    assert now!("w-sources").instant == 125
    advance_monotonic(clock, 2_000)
    assert now!("w-sources").instant == 127
  end
end
