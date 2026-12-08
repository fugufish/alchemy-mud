defmodule AlchemyCalendar.Definition do
  @moduledoc """
  One stored calendar revision.

  List-valued fields are Postgres arrays. `months`, `seasons`, and
  `holidays` are virtual views of those arrays. `hydrate/1` and
  `to_storage/1` convert between the two shapes. They do not validate
  the calendar.
  """

  use Ecto.Schema

  alias AlchemyCalendar.Definition.Holiday
  alias AlchemyCalendar.Definition.Month
  alias AlchemyCalendar.Definition.Season

  schema "calendar_revisions" do
    field(:world_id, :string)
    field(:revision, :integer)
    field(:hours_per_day, :integer)
    field(:minutes_per_hour, :integer)
    field(:month_names, {:array, :string})
    field(:month_days, {:array, :integer})
    field(:weekdays, {:array, :string})
    field(:season_names, {:array, :string}, default: [])
    field(:season_start_days, {:array, :integer}, default: [])
    field(:season_end_days, {:array, :integer}, default: [])
    field(:holiday_names, {:array, :string}, default: [])
    field(:holiday_months, {:array, :integer}, default: [])
    field(:holiday_days, {:array, :integer}, default: [])
    field(:dawn_start, :integer)
    field(:day_start, :integer)
    field(:dusk_start, :integer)
    field(:night_start, :integer)
    field(:used_at, :utc_datetime_usec)

    field(:months, {:array, :any}, virtual: true, default: [])
    field(:seasons, {:array, :any}, virtual: true, default: [])
    field(:holidays, {:array, :any}, virtual: true, default: [])

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @doc """
  Builds `months`, `seasons`, and `holidays` from the stored parallel arrays.

  Raises `ArgumentError` when a group of parallel arrays has unequal lengths.
  """
  @spec hydrate(t()) :: t()
  def hydrate(%__MODULE__{} = definition) do
    months = zip!([definition.month_names, definition.month_days], "month", &month/1)

    seasons =
      zip!(
        [definition.season_names, definition.season_start_days, definition.season_end_days],
        "season",
        &season/1
      )

    holidays =
      zip!(
        [definition.holiday_names, definition.holiday_months, definition.holiday_days],
        "holiday",
        &holiday/1
      )

    %{definition | months: months, seasons: seasons, holidays: holidays}
  end

  @doc """
  Turns `months`, `seasons`, and `holidays` into stored array values.

  The map contains `:month_names`, `:month_days`, `:season_names`,
  `:season_start_days`, `:season_end_days`, `:holiday_names`,
  `:holiday_months`, and `:holiday_days`. `weekdays` is already an array
  and is not included.
  """
  @spec to_storage(t()) :: %{
          month_names: [String.t()],
          month_days: [integer()],
          season_names: [String.t()],
          season_start_days: [integer()],
          season_end_days: [integer()],
          holiday_names: [String.t()],
          holiday_months: [integer()],
          holiday_days: [integer()]
        }
  def to_storage(%__MODULE__{} = definition) do
    %{
      month_names: Enum.map(definition.months, & &1.name),
      month_days: Enum.map(definition.months, & &1.days),
      season_names: Enum.map(definition.seasons, & &1.name),
      season_start_days: Enum.map(definition.seasons, & &1.start_day),
      season_end_days: Enum.map(definition.seasons, & &1.end_day),
      holiday_names: Enum.map(definition.holidays, & &1.name),
      holiday_months: Enum.map(definition.holidays, & &1.month),
      holiday_days: Enum.map(definition.holidays, & &1.day)
    }
  end

  defp month([name, days]), do: %Month{name: name, days: days}

  defp season([name, start_day, end_day]) do
    %Season{name: name, start_day: start_day, end_day: end_day}
  end

  defp holiday([name, month, day]), do: %Holiday{name: name, month: month, day: day}

  defp zip!(lists, group, mapper) do
    lengths = Enum.map(lists, &length/1)

    case Enum.uniq(lengths) do
      [_] ->
        Enum.zip_with(lists, mapper)

      _ ->
        raise ArgumentError,
              "parallel #{group} arrays have unequal lengths: #{inspect(lengths)}"
    end
  end
end
