defmodule AlchemyCalendar.WorldClockStorageTest do
  use ExUnit.Case, async: false

  @moduletag :capture_log

  import WorldClockFixtures

  alias WorldClockFixtures.FailingStorage

  setup do
    :ok = checkout_shared!()
    {:ok, clock: fake_clock()}
  end

  defp persisted(world_id), do: {clock_row(world_id), revision_rows()}

  test "surfaces unavailable storage without creating a replacement epoch", %{clock: clock} do
    create_revision!("w-stored")
    create_revision!("w-unstarted")
    start_clocks!(clock, storage: FailingStorage)
    FailingStorage.fail!(false)

    view!(clock(:start_world, ["w-stored", 1, [epoch_year: 40]]))
    advance_monotonic(clock, 15_000)
    assert now!("w-stored").instant == 1
    before = persisted("w-stored")

    # Writes fail on a running worker: no state change is reported or kept.
    FailingStorage.fail!(true)
    advance_utc(clock, 5_000)

    for {fun, args} <- [pause: [], set_time: [400], set_rate: [{2, 1}], rebase: [1]] do
      assert {:error, {:storage, _}} = clock(fun, ["w-stored" | args]), "#{fun}"
    end

    assert {:error, {:storage, _}} = clock(:checkpoint, ["w-stored"])

    FailingStorage.fail!(false)
    assert persisted("w-stored") == before

    # The failed checkpoint did not publish a new monotonic baseline.
    advance_monotonic(clock, 500)
    view = now!("w-stored")
    assert {view.instant, view.paused, view.rate} == {1, false, {1, 15}}
    assert view.moment.year == 40

    # A failed load at restart is a storage error, never a fresh epoch.
    stop_clocks!()
    advance_utc(clock, 60_000)
    start_clocks!(clock, storage: FailingStorage)
    FailingStorage.fail!(true)
    clocks_before = clock_count()

    assert {:error, {:storage, _}} = clock(:now, ["w-stored"])
    assert {:error, {:storage, _}} = apply(AlchemyCalendar, :now, ["w-stored"])
    assert {:error, {:storage, _}} = clock(:set_time, ["w-stored", 0])
    assert {:error, {:storage, _}} = clock(:start_world, ["w-unstarted", 1])

    FailingStorage.fail!(false)
    assert persisted("w-stored") == before
    assert clock_count() == clocks_before
    assert clock_row("w-unstarted") == nil
    assert get_revision("w-unstarted", 1).used_at == nil

    # Once storage returns, the persisted clock is restored, not recreated.
    restored = now!("w-stored")
    assert restored.instant == 0
    assert restored.moment.year == 40
    assert clock_row("w-stored").epoch_year == 40
    assert clock_row("w-stored").instant_minutes == 0

    assert {clock_row("w-stored").rate_numerator, clock_row("w-stored").rate_denominator} ==
             {1, 15}
  end
end
