defmodule AlchemyCalendar.Moment do
  @moduledoc "A calendar date and time resolved from a game-minute instant."

  defstruct [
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
  ]

  @type t :: %__MODULE__{}
end
