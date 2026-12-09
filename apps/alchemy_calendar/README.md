# Alchemy Calendar

`alchemy_calendar` stores versioned calendar definitions by world ID and
converts a nonnegative game-minute instant into an
`AlchemyCalendar.Moment`. It has no application callback or repository of
its own; revisions use `Alchemy.Repo`. The plugin starts a world-clock
supervisor, which starts per-world workers and checkpoint timers lazily.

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

## World clock

The plugin also owns one durable clock per world. A clock is created
explicitly; there is no implicit world, epoch, or revision creation. The
clock supervisor is declared by the calendar manifest and starts at plugin
boot with no per-world workers (no boot-time row scan). A worker starts on
first use of its world. Enable the plugin and run migrations
before starting it, including the `world_clocks` migration. No seed data or
test accounts are required.

### Create a world clock

`start_world/3` creates the clock for a world at instant `0` on an existing
calendar revision and marks that revision used in the same transaction:

```elixir
{:ok, definition} = AlchemyCalendar.create_revision("world-7", attrs)

{:ok, view} =
  AlchemyCalendar.WorldClock.start_world("world-7", definition.revision,
    epoch_year: 12,
    rate: {1, 1}
  )
```

Options:

- `epoch_year:` positive integer, default `1`. Instant zero is day one of
  the world's epoch year. The epoch year is immutable after start.
- `rate:` `{numerator, denominator}` game minutes per real second, both
  positive integers, default `{1, 1}` (one game minute per real second).

`start_world/3` returns `{:ok, %AlchemyCalendar.WorldClock.View{}}`. It
returns `{:error, :already_started}` when the world already has a clock,
`{:error, :unknown_revision}` when the revision does not exist, or a
validation error such as `{:error, :invalid_world_id}`,
`{:error, :invalid_revision}`, `{:error, :invalid_epoch_year}`,
`{:error, :invalid_rate}`, or `{:error, {:unknown_options, unknown}}`. A
malformed `world_id` (not a binary, blank, containing NUL, invalid UTF-8,
or longer than 255 bytes) returns `{:error, :invalid_world_id}` here.

### Read the clock

```elixir
{:ok, view} = AlchemyCalendar.now("world-7")
{:ok, view} = AlchemyCalendar.WorldClock.now("world-7")
```

Both return the same coherent `{:ok, %AlchemyCalendar.WorldClock.View{}}`:

- `instant` - nonnegative game minutes since day one of the epoch year.
- `moment` - the T46 `AlchemyCalendar.Moment` for that instant. Only
  `moment.year` is shifted by `epoch_year - 1`; weekday, season, and phase
  follow normal T46 conversion.
- `revision` - the selected calendar revision.
- `rate` - `{numerator, denominator}` game minutes per real second.
- `paused` - whether the clock is paused.

A malformed `world_id` returns `{:error, :unknown_world}` for `now/1`, just
as an id with no clock does. Storage failures return
`{:error, {:storage, reason}}`. When the calendar plugin is not running,
calls return `{:error, :not_running}`.

### Admin operations

All admin operations are serialized per world. A successful operation folds
elapsed time at the old rate and pause state, applies the change, persists
the new anchor atomically, and returns the resulting `now/1` view. A failed
call changes nothing.

```elixir
{:ok, view} = AlchemyCalendar.WorldClock.set_time("world-7", 500)
{:ok, view} = AlchemyCalendar.WorldClock.pause("world-7")
{:ok, view} = AlchemyCalendar.WorldClock.resume("world-7")
{:ok, view} = AlchemyCalendar.WorldClock.set_rate("world-7", {3, 1})
{:ok, view} = AlchemyCalendar.WorldClock.rebase("world-7", 2)
:ok = AlchemyCalendar.WorldClock.checkpoint("world-7")
```

- `set_time/2` sets the game instant (a nonnegative integer). It may move
  backward and resets the sub-minute fraction.
- `pause/1` stops game-time advance. Returns `{:error, :already_paused}` when
  already paused.
- `resume/1` restarts game-time advance. Returns `{:error, :not_paused}` when
  already running.
- `set_rate/2` sets `{numerator, denominator}`. Time already accrued is kept
  at the old rate; the new rate applies after the change.
- `rebase/2` moves the clock to another existing calendar revision of the
  same world and marks that revision used in the same transaction. The game
  instant is unchanged and old revisions remain immutable.
- `checkpoint/1` persists the current clock state and returns `:ok` or
  `{:error, reason}`.

Every admin call returns `{:error, :unknown_world}` for a malformed
`world_id` (not a binary, blank, containing NUL, invalid UTF-8, or longer
than 255 bytes), because it cannot name a world. The same error is returned
when a well-formed id has no clock. Thus only `start_world/3` reports
`{:error, :invalid_world_id}` for malformed ids. Admin calls can also return
`{:error, {:storage, reason}}` when storage fails, or
`{:error, :not_running}` when the plugin is not running. Folding elapsed
time can return `{:error, :overflow}` if the instant or carried fraction
exceeds the database bigint limit. `rebase/2` can also return
`{:error, :unknown_revision}`. Invalid input returns a validation error
(for example `:invalid_instant`, `:invalid_rate`, or `:invalid_revision`),
and a rejected database write returns its changeset. Failed calls leave
persisted clock fields and calendar revision unchanged.

### Time, restart, and offline behavior

Running elapsed time uses a monotonic clock, not core scheduler ticks. The
core tick scheduler is not the clock source and does not affect `now/1`.

After a restart, the clock is restored lazily on first use. Offline game
time advances by the UTC interval since the last persisted anchor at the
world's configured rate. While paused, no game time advances, including
across a restart or a large forward UTC jump.

A backward UTC jump applies no offline time, preserves the last checkpointed
instant and sub-minute remainder, re-anchors to the observed UTC, and is
reported. A forward UTC jump above `:large_forward_utc_seconds` applies the
full offline elapsed time and is reported for review. A paused large forward
jump still moves the UTC anchor and is reported, but does not advance game
time. Restarts never report an instant below the last checkpoint; running
progress since the last checkpoint is recovered from UTC on restart.

### Configuration and anomaly reporting

Application config (defaulted in `apps/alchemy_calendar/mix.exs`):

- `:large_forward_utc_seconds` - positive integer threshold for a reported
  forward UTC jump. Default `86_400`. The supervisor reads this value when
  it starts, so changing it requires restarting the plugin.

`checkpoint_interval_ms` is a separate `AlchemyCalendar.WorldClock.Supervisor.start_link/1`
option intended for tests and embedding. The manifest starts the supervisor
with defaults, so production uses a 1000 ms checkpoint timer; this interval
is not configurable through application environment. The option accepts a
positive integer or `:infinity` to disable timer arming. `checkpoint/1` uses
the same checkpoint path.

When a backward or reportable forward UTC jump is detected while restoring
a clock, the worker emits telemetry event
`[:alchemy_calendar, :world_clock, :utc_jump]` with measurements
`%{delta_ms: delta_ms}` and metadata
`%{world_id: world_id, direction: :backward | :forward, delta_seconds: delta_seconds, threshold_seconds: threshold_seconds}`.
For `:backward`, `delta_ms` is negative and `delta_seconds` is its integer
division by 1000, truncated toward zero; it is zero for a backward jump of
less than one second, and negative for larger jumps. The event
fires only during restore, not while a clock is already running. The worker
also logs a warning. A paused large forward jump is still reported.
