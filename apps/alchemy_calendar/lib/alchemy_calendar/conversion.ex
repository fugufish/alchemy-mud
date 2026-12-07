defmodule AlchemyCalendar.Conversion do
  @moduledoc "Pure conversion from game minutes to calendar moments."

  alias AlchemyCalendar.Definition
  alias AlchemyCalendar.Moment

  @doc """
  Converts a nonnegative game-minute instant using a validated definition.

  A definition with empty virtual lists and populated storage arrays, such as
  one from `Repo.get/2`, is hydrated first.
  """
  @spec convert(Definition.t(), integer()) ::
          {:ok, Moment.t()} | {:error, :negative_instant | :invalid_instant}
  def convert(_definition, instant) when not is_integer(instant),
    do: {:error, :invalid_instant}

  def convert(_definition, instant) when instant < 0,
    do: {:error, :negative_instant}

  def convert(%Definition{} = definition, instant) do
    definition = hydrate_stored(definition)
    minutes_per_day = definition.hours_per_day * definition.minutes_per_hour
    day_index = div(instant, minutes_per_day)
    days_per_year = Enum.sum(Enum.map(definition.months, & &1.days))
    day_of_year = rem(day_index, days_per_year) + 1
    year = div(day_index, days_per_year) + 1
    {month, month_name, day} = month_and_day(definition.months, day_of_year, 1)
    minute_of_day = rem(instant, minutes_per_day)
    weekday_index = rem(day_index, length(definition.weekdays))

    season =
      Enum.find(definition.seasons, fn season ->
        season.start_day <= day_of_year and day_of_year <= season.end_day
      end)

    holiday =
      Enum.find(definition.holidays, fn holiday ->
        holiday.month == month and holiday.day == day
      end)

    {:ok,
     %Moment{
       instant: instant,
       world_id: definition.world_id,
       revision: definition.revision,
       year: year,
       month: month,
       month_name: month_name,
       day: day,
       day_of_year: day_of_year,
       weekday: Enum.at(definition.weekdays, weekday_index),
       weekday_index: weekday_index,
       season: if(season, do: season.name),
       holiday: if(holiday, do: holiday.name),
       phase: phase(definition, minute_of_day),
       hour: div(minute_of_day, definition.minutes_per_hour),
       minute: rem(minute_of_day, definition.minutes_per_hour),
       minute_of_day: minute_of_day
     }}
  end

  defp hydrate_stored(%Definition{months: [], month_names: [_ | _]} = definition) do
    Definition.hydrate(definition)
  end

  defp hydrate_stored(%Definition{} = definition), do: definition

  defp month_and_day([month | rest], day, index) when day > month.days,
    do: month_and_day(rest, day - month.days, index + 1)

  defp month_and_day([month | _], day, index), do: {index, month.name, day}

  defp phase(definition, minute) do
    cond do
      minute < definition.dawn_start -> :night
      minute < definition.day_start -> :dawn
      minute < definition.dusk_start -> :day
      minute < definition.night_start -> :dusk
      true -> :night
    end
  end
end
