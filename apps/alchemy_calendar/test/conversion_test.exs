defmodule AlchemyCalendar.ConversionTest do
  use ExUnit.Case, async: true

  defp convert(definition, instant) do
    apply(Module.concat(["AlchemyCalendar", "Conversion"]), :convert, [definition, instant])
  end

  test "converts the epoch instant deterministically, including hour and minute of day" do
    definition = CalendarFixtures.definition()
    assert {:ok, epoch} = convert(definition, 0)

    assert Map.take(epoch, [
             :instant,
             :world_id,
             :revision,
             :year,
             :month,
             :month_name,
             :day,
             :day_of_year,
             :weekday,
             :weekday_index,
             :season,
             :holiday,
             :phase,
             :hour,
             :minute,
             :minute_of_day
           ]) == %{
             instant: 0,
             world_id: "w-test",
             revision: 1,
             year: 1,
             month: 1,
             month_name: "Frost",
             day: 1,
             day_of_year: 1,
             weekday: "One",
             weekday_index: 0,
             season: "Cold",
             holiday: nil,
             phase: :night,
             hour: 0,
             minute: 0,
             minute_of_day: 0
           }

    assert {:ok, later} = convert(definition, 98)

    assert {later.month_name, later.day, later.minute_of_day, later.hour, later.minute,
            later.phase, later.weekday} ==
             {"Frost", 3, 18, 1, 8, :day, "Three"}

    assert {:ok, no_season} = convert(CalendarFixtures.definition(seasons: []), 0)
    assert no_season.season == nil
  end

  test "rolls over month, year, and season boundaries; weekday advances across the year boundary; rejects a negative instant" do
    definition = CalendarFixtures.definition()

    moments =
      for day <- [2, 3, 5, 6, 7, 8, 9], into: %{} do
        {:ok, moment} = convert(definition, day * 40)
        {day, moment}
      end

    assert {moments[2].month_name, moments[2].day, moments[2].season} == {"Frost", 3, "Cold"}
    assert {moments[3].month_name, moments[3].day, moments[3].season} == {"Thaw", 1, "Warm"}
    assert moments[6].season == "Warm"
    assert moments[7].season == "Cold"

    assert {moments[8].year, moments[8].month_name, moments[8].day, moments[8].weekday_index} ==
             {1, "Sun", 4, 0}

    assert {moments[9].year, moments[9].month_name, moments[9].day, moments[9].weekday_index} ==
             {2, "Frost", 1, 1}

    assert moments[5].holiday == nil
    assert {moments[6].holiday, moments[6].day_of_year} == {"Midsun", 7}
    assert convert(definition, -1) == {:error, :negative_instant}

    for invalid <- [1.5, "1", nil],
        do: assert(convert(definition, invalid) == {:error, :invalid_instant})
  end

  test "resolves phase at the minute before and at each boundary, including night wrapping past midnight to dawn" do
    definition = CalendarFixtures.definition()

    for {boundary, before, after_phase} <- [
          {5, :night, :dawn},
          {10, :dawn, :day},
          {25, :day, :dusk},
          {30, :dusk, :night}
        ] do
      assert {:ok, prior} = convert(definition, boundary - 1)
      assert {:ok, at} = convert(definition, boundary)
      assert prior.phase == before
      assert at.phase == after_phase
    end

    for minute <- [39, 40, 44] do
      assert {:ok, moment} = convert(definition, minute)
      assert moment.phase == :night
    end

    assert {:ok, dawn} = convert(definition, 45)
    assert dawn.phase == :dawn
  end

  test "is deterministic for repeated conversion of the same instant" do
    definition = CalendarFixtures.definition()
    assert convert(definition, 0) == convert(definition, 0)
    assert convert(definition, 10_000_007) == convert(definition, 10_000_007)
  end

  test "hydrates a definition that only has storage arrays before converting" do
    definition = CalendarFixtures.definition()

    storage =
      apply(Module.concat(["AlchemyCalendar", "Definition"]), :to_storage, [definition])

    stored =
      struct!(
        Module.concat(["AlchemyCalendar", "Definition"]),
        Map.merge(storage, %{
          world_id: definition.world_id,
          revision: definition.revision,
          hours_per_day: definition.hours_per_day,
          minutes_per_hour: definition.minutes_per_hour,
          weekdays: definition.weekdays,
          dawn_start: definition.dawn_start,
          day_start: definition.day_start,
          dusk_start: definition.dusk_start,
          night_start: definition.night_start
        })
      )

    assert stored.months == []
    assert stored.month_names != []
    assert convert(stored, 0) == convert(definition, 0)
    assert convert(stored, 98) == convert(definition, 98)
  end
end
