defmodule CalendarFixtures do
  def valid_attrs do
    %{
      months: [{"Frost", 3}, {"Thaw", 2}, {"Sun", 4}],
      weekdays: ["One", "Two", "Three", "Four"],
      hours_per_day: 4,
      minutes_per_hour: 10,
      seasons: [{"Cold", 1, 3}, {"Warm", 4, 7}, {"Cold", 8, 9}],
      holidays: [{"Midsun", 3, 2}],
      dawn_start: 5,
      day_start: 10,
      dusk_start: 25,
      night_start: 30
    }
  end

  def definition(overrides \\ []) do
    attrs = Map.merge(valid_attrs(), Map.new(overrides))
    namespace = Module.concat(["AlchemyCalendar", "Definition"])

    months =
      Enum.map(attrs.months, fn {name, days} ->
        struct(Module.concat(namespace, "Month"), name: name, days: days)
      end)

    seasons =
      Enum.map(attrs.seasons, fn {name, start_day, end_day} ->
        struct(Module.concat(namespace, "Season"),
          name: name,
          start_day: start_day,
          end_day: end_day
        )
      end)

    holidays =
      Enum.map(attrs.holidays, fn {name, month, day} ->
        struct(Module.concat(namespace, "Holiday"), name: name, month: month, day: day)
      end)

    struct(
      namespace,
      Map.merge(attrs, %{
        world_id: "w-test",
        revision: 1,
        months: months,
        seasons: seasons,
        holidays: holidays
      })
    )
  end

  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} -> {message, opts} end)
  end

  def revision_count do
    %{rows: [[count]]} = Alchemy.Repo.query!("SELECT count(*) FROM calendar_revisions")
    count
  end
end
