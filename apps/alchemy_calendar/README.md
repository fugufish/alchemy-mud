# Alchemy Calendar

`alchemy_calendar` stores versioned calendar definitions by world ID and
converts a nonnegative game-minute instant into an
`AlchemyCalendar.Moment`. It has no application callback, repository, or
scheduler of its own; revisions use `Alchemy.Repo`.

## Enable and migrate

The `alchemy` release ships this app with `:load`, so its migration is
available without starting the app. Enable it in runtime configuration:

```elixir
config :alchemy_runtime, :plugins, [:alchemy_calendar, :alchemy_telnet]
```

Migrations do not run at boot. With the plugin enabled, migrate before
starting the release:

```sh
bin/alchemy eval "Alchemy.Release.migrate()"
bin/alchemy start
```

## Create and convert a revision

`create_revision/2` stores the next revision number for a world and returns a
hydrated definition. Pass scalar values as integers. Month, season, and
holiday entries can be tuples or maps with atom or string keys; weekdays are
strings.

```elixir
attrs = %{
  hours_per_day: 24,
  minutes_per_hour: 60,
  months: [{"Frostwane", 30}, {"Thaw", 31}],
  weekdays: ["Moonday", "Starday", "Sunday"],
  seasons: [{"Winter", 1, 30}, {"Spring", 31, 61}],
  holidays: [{"Founding", 1, 1}],
  dawn_start: 360,
  day_start: 420,
  dusk_start: 1080,
  night_start: 1140
}

{:ok, definition} = AlchemyCalendar.create_revision("world-7", attrs)
{:ok, moment} = AlchemyCalendar.Conversion.convert(definition, 0)
```

`create_revision/2` returns `{:ok, definition}` or `{:error, changeset}`.
`update_revision/2` edits an unused revision in place and returns the same
success shape, or `{:error, changeset}`, `{:error, :revision_in_use}`, or
`{:error, :not_found}`. An invalid change returns an Ecto changeset with
field errors. `mark_used/1` locks a revision and returns `{:ok, definition}`;
repeating it is safe and preserves the original `used_at` and `updated_at`.
A missing revision returns `{:error, :not_found}`. Use `get_revision/2` to
read a revision; it returns a hydrated definition or `nil`.

## Calendar rules

- Game minute `0` is year 1, month 1, day 1, at 00:00. Years, months, and
  days are 1-based; hour, minute, and weekday index are 0-based.
- Years have a fixed length equal to the sum of month lengths. Weekdays
  advance continuously across year boundaries and do not reset each year.
- Seasons use inclusive, 1-based day-of-year ranges. When seasons are
  supplied, their ranges must cover the full year without gaps or overlaps.
  A season crossing New Year is represented by two ranges. An empty season
  list produces `season: nil`.
- Phase boundaries are start-inclusive minute-of-day values. Their order is
  `dawn_start < day_start < dusk_start < night_start`; night wraps from
  `night_start` through midnight up to `dawn_start`.
- Holidays use a 1-based month index and day within that month. Duplicate
  holiday dates are invalid. No holiday produces `holiday: nil`.
- Negative instants return `{:error, :negative_instant}`; non-integer
  instants return `{:error, :invalid_instant}`.

`AlchemyCalendar.Moment` contains `instant`, `world_id`, `revision`, `year`,
`month`, `month_name`, `day`, `day_of_year`, `weekday`, `weekday_index`,
`season`, `holiday`, `phase`, `hour`, `minute`, and `minute_of_day`.
