defmodule AlchemyCalendar.WorldClockAdminTest do
  use ExUnit.Case, async: false

  @moduletag :capture_log

  import WorldClockFixtures

  @bigint_overflow 9_223_372_036_854_775_808

  setup do
    :ok = checkout_shared!()
    {:ok, clock: fake_clock()}
  end

  defp persisted(world_id), do: {clock_row(world_id), revision_rows()}

  defp assert_validation_error(result) do
    assert {:error, reason} = result
    refute reason == :unknown_world
    refute match?({:storage, _}, reason)
  end

  defp assert_row(world_id, expected) do
    row = clock_row(world_id)

    for {field, value} <- expected do
      actual =
        case field do
          :remainder -> {row.remainder_numerator, row.remainder_denominator}
          :rate -> {row.rate_numerator, row.rate_denominator}
          :anchor_utc -> if same_instant?(row.anchor_utc, value), do: value, else: row.anchor_utc
          field -> Map.fetch!(row, field)
        end

      assert actual == value, "#{field}: expected #{inspect(value)}, got #{inspect(actual)}"
    end
  end

  test "commits each valid admin operation atomically and returns the resulting view", %{
    clock: clock
  } do
    create_revision!("w-admin")
    create_revision!("w-admin", %{hours_per_day: 5})
    start_clocks!(clock)
    # This explicit rate preserves the admin remainder sequence; it is not the default.
    view!(clock(:start_world, ["w-admin", 1, [rate: {1, 1}]]))
    first_revision = get_revision("w-admin", 1)
    assert first_revision.used_at
    assert get_revision("w-admin", 2).used_at == nil

    # set_time
    advance_monotonic(clock, 1_500)
    advance_utc(clock, 10_000)
    view = view!(clock(:set_time, ["w-admin", 500]))
    assert view.instant == 500
    assert view.moment == expected_moment("w-admin", 1, 500, 1)
    assert now!("w-admin") == view
    assert_row("w-admin", instant_minutes: 500, remainder: {0, 1}, anchor_utc: utc(clock))

    advance_monotonic(clock, 1_000)
    assert now!("w-admin").instant == 501

    # pause folds the running 1.5 minutes at the old state first
    advance_monotonic(clock, 1_500)
    advance_utc(clock, 7_000)
    view = view!(clock(:pause, ["w-admin"]))
    assert {view.instant, view.paused} == {502, true}
    assert now!("w-admin") == view

    assert_row("w-admin",
      instant_minutes: 502,
      remainder: {1, 2},
      paused: true,
      anchor_utc: utc(clock)
    )

    advance_monotonic(clock, 10_000)
    assert now!("w-admin").instant == 502

    # a paused checkpoint folds zero but still re-anchors
    advance_utc(clock, 3_000)
    checkpoint!("w-admin")
    assert_row("w-admin", instant_minutes: 502, remainder: {1, 2}, anchor_utc: utc(clock))

    # resume
    advance_monotonic(clock, 5_000)
    advance_utc(clock, 2_000)
    view = view!(clock(:resume, ["w-admin"]))
    assert {view.instant, view.paused} == {502, false}
    assert now!("w-admin") == view

    assert_row("w-admin",
      instant_minutes: 502,
      remainder: {1, 2},
      paused: false,
      anchor_utc: utc(clock)
    )

    advance_monotonic(clock, 500)
    assert now!("w-admin").instant == 503

    # set_rate folds elapsed time under the old rate, keeping the fraction
    advance_monotonic(clock, 250)
    advance_utc(clock, 1_000)
    view = view!(clock(:set_rate, ["w-admin", {3, 1}]))
    assert {view.instant, view.rate} == {503, {3, 1}}
    assert now!("w-admin") == view

    assert_row("w-admin",
      instant_minutes: 503,
      remainder: {1, 4},
      rate: {3, 1},
      anchor_utc: utc(clock)
    )

    advance_monotonic(clock, 250)
    assert now!("w-admin").instant == 504

    # 0.3 minute accrued at 3/1, then carried exactly into a 1/7 rate
    advance_monotonic(clock, 100)
    advance_utc(clock, 1_000)
    view = view!(clock(:set_rate, ["w-admin", {1, 7}]))
    assert {view.instant, view.rate} == {504, {1, 7}}

    assert_row("w-admin",
      instant_minutes: 504,
      remainder: {3, 10},
      rate: {1, 7},
      anchor_utc: utc(clock)
    )

    advance_monotonic(clock, 4_899)
    assert now!("w-admin").instant == 504
    advance_monotonic(clock, 1)
    assert now!("w-admin").instant == 505

    # rebase to an explicit new revision
    advance_utc(clock, 1_000)
    view = view!(clock(:rebase, ["w-admin", 2]))
    assert {view.instant, view.revision} == {505, 2}
    assert view.moment.revision == 2
    assert view.moment == expected_moment("w-admin", 2, 505, 1)
    assert now!("w-admin") == view
    assert_row("w-admin", instant_minutes: 505, revision: 2, anchor_utc: utc(clock))

    assert get_revision("w-admin", 2).used_at
    unchanged = get_revision("w-admin", 1)
    assert unchanged.hours_per_day == 4
    assert unchanged.used_at == first_revision.used_at
    assert unchanged.updated_at == first_revision.updated_at

    last_row = clock_row("w-admin")
    stop_clocks!()
    advance_utc(clock, 2 * 86_400_000)
    start_clocks!(clock)
    assert now!("w-admin").instant == last_row.instant_minutes

    assert_row("w-admin",
      instant_minutes: last_row.instant_minutes,
      remainder: {last_row.remainder_numerator, last_row.remainder_denominator},
      anchor_utc: utc(clock)
    )
  end

  test "rejects invalid admin requests without changing persisted state", %{clock: clock} do
    create_revision!("w-invalid")
    create_revision!("w-other")
    create_revision!("w-other")
    create_revision!("w-epoch")
    start_clocks!(clock)
    view!(clock(:start_world, ["w-invalid", 1]))

    check = fn fun, args ->
      before = persisted("w-invalid")
      advance_monotonic(clock, 1_234)
      advance_utc(clock, 5_000)
      assert_validation_error(clock(fun, args))
      assert persisted("w-invalid") == before, "#{fun}#{inspect(args)} changed persisted state"
    end

    for instant <- [-1, 1.5, "10", nil, @bigint_overflow] do
      check.(:set_time, ["w-invalid", instant])
    end

    check.(:resume, ["w-invalid"])

    for rate <- [
          {0, 1},
          {1, 0},
          {-1, 2},
          {1, -2},
          {1.5, 1},
          {1, 1, 1},
          :fast,
          {@bigint_overflow, 1},
          {1, @bigint_overflow}
        ] do
      check.(:set_rate, ["w-invalid", rate])
    end

    for revision <- [99, 0, -1, "1", nil, 2] do
      check.(:rebase, ["w-invalid", revision])
    end

    assert view!(clock(:pause, ["w-invalid"])).paused
    check.(:pause, ["w-invalid"])
    assert view!(clock(:resume, ["w-invalid"])).paused == false

    for {fun, args} <- [
          set_time: [10],
          pause: [],
          resume: [],
          set_rate: [{2, 1}],
          rebase: [1]
        ] do
      assert {:error, :unknown_world} = clock(fun, ["w-nope" | args])
    end

    assert clock_row("w-nope") == nil

    # start_world refuses duplicates, missing revisions and invalid overrides.
    clocks_before = clock_count()
    revisions_before = revision_rows()

    for args <- [
          ["w-invalid", 1],
          ["w-norevision", 1],
          ["w-epoch", 5],
          ["w-epoch", 1, [epoch_year: 0]],
          ["w-epoch", 1, [epoch_year: -1]],
          ["w-epoch", 1, [epoch_year: 1.5]],
          ["w-epoch", 1, [rate: {0, 1}]],
          ["w-epoch", 1, [rate: {1, 0}]],
          ["", 1],
          [<<0>>, 1]
        ] do
      assert_validation_error(clock(:start_world, args))
    end

    assert clock_count() == clocks_before
    assert revision_rows() == revisions_before
    assert get_revision("w-epoch", 1).used_at == nil
  end

  test "allows explicit backward set_time and then advances monotonically", %{clock: clock} do
    create_revision!("w-rewind")
    start_clocks!(clock)
    # This explicit rate preserves the set_time arithmetic; it is not the default.
    view!(clock(:start_world, ["w-rewind", 1, [rate: {1, 1}]]))

    advance_monotonic(clock, 100_700)
    assert now!("w-rewind").instant == 100

    view = view!(clock(:set_time, ["w-rewind", 10]))
    assert view.instant == 10
    assert_row("w-rewind", instant_minutes: 10, remainder: {0, 1})

    # The 0.7 minute accrued before set_time is discarded with the baseline.
    advance_monotonic(clock, 400)
    assert now!("w-rewind").instant == 10

    instants =
      for step <- [600, 0, 1, 998, 1, 3_000, 0, 60_000] do
        advance_monotonic(clock, step)
        now!("w-rewind").instant
      end

    assert instants == Enum.sort(instants)
    assert List.first(instants) == 11
    assert List.last(instants) == 75

    checkpoint!("w-rewind")
    assert_row("w-rewind", instant_minutes: 75, remainder: {0, 1})

    restart_clocks!(clock)
    assert now!("w-rewind").instant == 75

    assert view!(clock(:set_time, ["w-rewind", 0])).instant == 0
    advance_monotonic(clock, 1_000)
    assert now!("w-rewind").instant == 1
  end

  test "rolls back the whole state and anchor when an atomic admin commit fails", %{
    clock: clock
  } do
    create_revision!("w-rollback")
    create_revision!("w-rollback", %{hours_per_day: 5})
    start_clocks!(clock, before_commit: before_commit_hook())
    view!(clock(:start_world, ["w-rollback", 1]))

    advance_monotonic(clock, 15_000)
    before = persisted("w-rollback")
    before_view = now!("w-rollback")

    assert {before_view.instant, before_view.paused, before_view.rate, before_view.revision} ==
             {1, false, {1, 15}, 1}

    arm_rollback!(true)

    for {fun, args} <- [
          set_time: [900],
          pause: [],
          set_rate: [{5, 1}],
          rebase: [2]
        ] do
      advance_utc(clock, 1_000)
      assert {:error, _} = clock(fun, ["w-rollback" | args]), "#{fun} should fail"
      assert persisted("w-rollback") == before, "#{fun} left partial state"
      assert get_revision("w-rollback", 2).used_at == nil
      assert now!("w-rollback") == before_view, "#{fun} published uncommitted state"
    end

    # The running baseline was not replaced: another 15 seconds reaches minute 2.
    advance_monotonic(clock, 15_000)
    assert now!("w-rollback").instant == 2

    arm_rollback!(false)
    assert view!(clock(:pause, ["w-rollback"])).paused
    paused = persisted("w-rollback")

    arm_rollback!(true)
    advance_utc(clock, 1_000)
    assert {:error, _} = clock(:resume, ["w-rollback"])
    assert persisted("w-rollback") == paused
    advance_monotonic(clock, 5_000)
    assert %{instant: 2, paused: true} = Map.take(now!("w-rollback"), [:instant, :paused])

    arm_rollback!(false)
    assert view!(clock(:resume, ["w-rollback"])).paused == false
    assert view!(clock(:set_time, ["w-rollback", 900])).instant == 900
    assert_row("w-rollback", instant_minutes: 900, paused: false)
  end
end
