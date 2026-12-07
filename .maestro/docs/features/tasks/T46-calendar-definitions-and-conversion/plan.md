# Plan: Calendar definitions and conversion
**Status:** Draft
**Task:** T46 Calendar definitions and conversion (#46)
**PRD:** none — source of truth is issue #46@e83c82d; QA plan `qa-plan.md`@2b25584

## Global constraints

Sources: issue #46 (scope, exclusions, AC1–AC4) and the approved `qa-plan.md`@`2b25584` (S1–S13, all automated, none user-facing). There is no PRD, architecture or UX document. Task 1 alone writes the failing tests for all thirteen scenarios. Later tasks may add supporting assertions, but they must not weaken those tests.

**Not user-facing.** No UI, seed data, throwaway accounts, flags, external services or stubs are needed. There is no sign-off step. Every scenario is an ExUnit test in `apps/alchemy_calendar/test`.

**Verified project facts (this worktree, `2b25584`).**
- The umbrella has `alchemy_core`, `alchemy_runtime` and `alchemy_fixture_plugin`.
- `apps/alchemy_fixture_plugin` is the template. Its `mix.exs` has the umbrella child keys (`build_path`, `config_path`, `deps_path`, `lockfile`), sets `env: [plugin_manifest: Module]` with no `mod:`, and depends on `{:alchemy_core, in_umbrella: true}`. Its `test_helper.exs` calls `Alchemy.TestSupport.setup_database!([app])` through `Module.concat` and `apply/3`, then `ExUnit.start()`.
- `AlchemyCore.PluginLoader.load/1` takes OTP app atoms and returns `{:ok, %{ids, registrations, children}}`. It checks `contract_version` against `Alchemy.Plugin.contract_version/0`.
- `Alchemy.Plugin.Manifest.migrations` defaults to the app's `priv/repo/migrations`. `AlchemyCore.Migrator` errors with `:missing_migrations_dir` when that directory does not exist.
- `Alchemy.TestSupport.setup_database!/1` migrates core plus the listed plugin apps on `Alchemy.Repo` (SQL sandbox), then switches to `:manual`.
- The committed `config :alchemy_runtime, :plugins, []` is asserted by `apps/alchemy_runtime/test/plugin_list_test.exs`. `Alchemy.Release.migrate/0` migrates only `Migrator.configured_plugins()`.
- Root `mix.exs` `releases/0` defines `alchemy` (runtime + core) and `alchemy_plugin_fixture` (adds `alchemy_fixture_plugin: :load`). There is no `rel/` directory.
- The root `.formatter.exs` already globs `apps/*/mix.exs` and `apps/*/{lib,test}/**/*.{ex,exs}`.

**Scope.** Build a new library plugin app, `apps/alchemy_calendar`, containing a manifest, one plugin-owned migration, Ecto schemas, a validation/revision context and a pure conversion module. Out of scope: live world clock, rebase, moons, leap rules, area mapping, and any runtime process. The schema must have no column or required field for these. The app has no `mod:`, no children, no registrations, no Repo of its own and no scheduler. It uses `Alchemy.Repo`.

**Release registration (decision).** Add exactly one line to root `mix.exs`: `alchemy_calendar: :load` in the `alchemy` release's `applications`, after `alchemy_core`. That ships the app and its `priv/repo/migrations` in the release. Do not change the committed `:alchemy_runtime, :plugins` list. That list is a deploy-time enable switch, and `plugin_list_test.exs` asserts that it is empty. Do not add a new release. Siblings T42/T43/T52/T55/T6 may edit the same `releases/0` block. Keep this edit to that single line so any merge conflict is a trivial line-union. Rejected: adding `:alchemy_calendar` to `config :alchemy_runtime, :plugins`. It breaks `plugin_list_test.exs` and enables the plugin by default, which is a product decision outside #46.

**Storage shape (decision).** Use one table, `calendar_revisions`, with one row per `(world_id, revision)`:

| Column | Type | Notes |
|---|---|---|
| `id` | bigserial PK | |
| `world_id` | `text` not null | Opaque. Any nonblank binary ≤ 255 bytes. Never parsed. |
| `revision` | `integer` not null | ≥ 1, assigned by the context. Unique index `(world_id, revision)`. |
| `hours_per_day`, `minutes_per_hour` | `integer` not null | DB `CHECK (> 0)` as a backstop. |
| `months` | `jsonb` not null | `embeds_many` `Month{name, days}`, ordered. |
| `weekdays` | `text[]` not null | `{:array, :string}`, ordered cycle. |
| `seasons` | `jsonb` not null default `[]` | `embeds_many` `Season{name, start_day, end_day}`. |
| `holidays` | `jsonb` not null default `[]` | `embeds_many` `Holiday{name, month, day}`. |
| `dawn_start`, `day_start`, `dusk_start`, `night_start` | `integer` not null | Minute-of-day. |
| `used_at` | `utc_datetime_usec` null | Revision lock. See below. |
| `inserted_at`, `updated_at` | `utc_datetime_usec` | |

Each save writes one row inside one `Alchemy.Repo.transaction/1`. A changeset error returns before insert or update, so no row is persisted. Rejected: separate child tables for months, seasons and holidays. They add multi-row writes and orphan risk without any query need. The definition is always loaded and converted whole.

**Edge conventions (decision).**
- **Calendar origin.** Game minute 0 is year 1, month 1, day 1, 00:00, and its weekday is `weekdays[0]`. Years, months and days are 1-based. `hour`, `minute` and the weekday index are 0-based.
- **Fixed year.** `days_per_year = sum(month.days)`. Let `minutes_per_day = hours_per_day * minutes_per_hour` and `day_index = div(instant, minutes_per_day)`. Then `year = div(day_index, days_per_year) + 1`, `day_of_year = rem(day_index, days_per_year) + 1`, and the weekday is `rem(day_index, length(weekdays))`. The weekday therefore never resets at a year boundary.
- **Seasons are day-of-year ranges, inclusive at both ends** (`start_day..end_day`, 1-based). They do not wrap. A season spanning the new year is written as two ranges with the same name. `seasons` is either `[]` (conversion returns `season: nil`), or the ranges sorted by `start_day` must exactly tile `1..days_per_year`: the first starts at 1, each next `start_day` is the previous `end_day + 1`, and the last ends at `days_per_year`. Each range needs `1 ≤ start_day ≤ end_day ≤ days_per_year`.
- **Phases are start-inclusive, end-exclusive minute-of-day boundaries.** Validation requires `0 ≤ dawn_start < day_start < dusk_start < night_start ≤ minutes_per_day - 1`. Resolution:
  - `:dawn` if `dawn_start ≤ m < day_start`
  - `:day` if `day_start ≤ m < dusk_start`
  - `:dusk` if `dusk_start ≤ m < night_start`
  - otherwise `:night`, which wraps from `night_start` through midnight to `dawn_start - 1`.
- **Holidays** are fixed `{month, day}`. The month is a 1-based index into `months`, and `1 ≤ day ≤ months[month].days`. At most one holiday per `{month, day}`. Names are nonblank.
- Month and weekday names are nonblank strings. Duplicate weekday or month names are allowed: they are labels, not keys.

**Field-specific errors (decision).** Errors live on the changeset and are read with `Ecto.Changeset.traverse_errors/2`. Pin these keys:

| Invalid input | Error location |
|---|---|
| `hours_per_day` ≤ 0 | `:hours_per_day` |
| `minutes_per_hour` ≤ 0 | `:minutes_per_hour` |
| empty `months` | `:months` |
| a month's `days` ≤ 0 | nested `months` entry, key `:days` |
| empty `weekdays` | `:weekdays` |
| season gap, overlap or out of range | `:seasons` |
| impossible holiday date or duplicate date | `:holidays` |
| out-of-range phase boundary | that boundary's field, e.g. `:dusk_start` |
| ordering violation | the first field that is not greater than its predecessor, e.g. `:dusk_start` when `dusk_start ≤ day_start` |
| `world_id` blank or missing | `:world_id` |

Cross-field checks (seasons, holidays, phase range) run only when the fields they depend on are valid. That avoids cascades of misleading errors.

**"Used" marking (decision).** `used_at` is nil until `AlchemyCalendar.mark_used/1` sets it. That call is a conditional `UPDATE … SET used_at = now() WHERE id = ? AND used_at IS NULL`. It is idempotent: marking an already-used revision returns it unchanged. It is the hook the later live-clock feature will call. Tests use it to simulate use (S12/S13). Rejected: deriving "used" from a clock or world table, which do not exist yet.

**Revision lock (decision).** `update_revision/2` runs in a transaction. It re-reads the row `FOR UPDATE` by `id`, which does not trust the caller's struct. If the row's `used_at` is set, it returns `{:error, :revision_in_use}` and writes nothing. An unused revision can be edited in place, through the same validation. `world_id`, `revision` and `used_at` are never cast on update. `create_revision/2` always creates the next revision number for the world (`max + 1`, or 1), whether or not earlier revisions are used. A concurrent create that races on the unique index returns `{:error, changeset}` with an error on `:revision`. Existing rows are never touched by create.

**Interfaces (pin before Task 1).**

| Interface | Contract |
|---|---|
| `AlchemyCalendar.Manifest.manifest/0` | `%Alchemy.Plugin.Manifest{id: :calendar, version: "0.1.0", contract_version: Alchemy.Plugin.contract_version()}`. `requires`, `registrations` and `children` are empty, and `migrations` keeps its default. |
| `AlchemyCalendar.Definition` | Ecto schema `calendar_revisions` with the fields above. `AlchemyCalendar.Definition.Month`, `.Season` and `.Holiday` are `embedded_schema`s with `@primary_key false`. The schema modules define fields only; changesets live in `AlchemyCalendar`. |
| `AlchemyCalendar.changeset(definition, attrs)` | Validation changeset for the non-identity fields (create and in-place update). |
| `AlchemyCalendar.create_revision(world_id, attrs)` | `{:ok, %Definition{revision: n}}` or `{:error, %Ecto.Changeset{}}`. `attrs` is a map with atom or string keys holding the definition fields. Transactional: one row or none. |
| `AlchemyCalendar.update_revision(%Definition{}, attrs)` | `{:ok, %Definition{}}`, `{:error, %Ecto.Changeset{}}`, `{:error, :revision_in_use}`, or `{:error, :not_found}`. |
| `AlchemyCalendar.mark_used(%Definition{})` | `{:ok, %Definition{used_at: %DateTime{}}}` or `{:error, :not_found}`. |
| `AlchemyCalendar.get_revision(world_id, revision)` | `%Definition{}` or `nil`. |
| `AlchemyCalendar.Conversion.convert(%Definition{}, instant)` | Pure. It does not read the Repo, the clock or process state. Returns `{:ok, %AlchemyCalendar.Moment{}}`, `{:error, :negative_instant}` for a negative integer, or `{:error, :invalid_instant}` for a non-integer. Assumes a definition that passed `changeset/2`. |
| `%AlchemyCalendar.Moment{}` | Exactly these fields: `instant`, `world_id`, `revision`, `year`, `month` (1-based index), `month_name`, `day` (1-based), `day_of_year` (1-based), `weekday` (name), `weekday_index` (0-based), `season` (name or `nil`), `holiday` (name or `nil`), `phase` (`:dawn` / `:day` / `:dusk` / `:night`), `hour` (0-based), `minute` (0-based), and `minute_of_day`. |

**Test discipline.** All DB tests are `async: false` and check out `Alchemy.Repo` from the sandbox in `setup`. Conversion-only tests may be `async: true`. Before Task 2 lands, the app's `test_helper.exs` fails while loading the missing manifest module, so the whole app is red. That is the accepted T33 pattern. Tests and support must reach not-yet-written modules through `Module.concat`, `struct/2` and `apply/3`, so that `mix compile --warnings-as-errors` stays clean in `:test` and `:prod`. Run from the worktree with `.env.worktree` sourced: `mix test` in `apps/alchemy_calendar`, the umbrella `mix test`, `mix compile --warnings-as-errors`, and `mix format --check-formatted`. Never hard-code `DB_PORT`. The pre-PR QA run of `mix test` is the controller's later `qa` dispatch.

**Key assumption tests.** S4 converts across a year boundary with `days_per_year` not divisible by the weekday cycle length, which proves the weekday does not reset. S5 converts at `night_start - 1`, `night_start`, `minutes_per_day - 1`, the next day's minute 0, and `dawn_start - 1`/`dawn_start`, which proves midnight wrap. S7–S11 assert that `count(calendar_revisions)` is 0 after each rejection.

## Waves

Three waves. Wave 1 (Task 1) writes every failing test, the app's `mix.exs` and its test support. Wave 2 (Task 2) adds the manifest, release line, migration and schema structs, which makes S1/S2 green and gives later tasks the struct. Wave 3 runs Task 3 (validation and revision context) and Task 4 (pure conversion) in parallel. They are file-disjoint and depend only on Task 2's struct and table. S13 goes green when both have landed. The wave-3 merge runs the full suite.

### Task 1. Write failing tests for S1–S13 and the app skeleton
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_calendar/mix.exs, apps/alchemy_calendar/test/test_helper.exs, apps/alchemy_calendar/test/support/calendar_fixtures.ex, apps/alchemy_calendar/test/manifest_test.exs, apps/alchemy_calendar/test/migration_test.exs, apps/alchemy_calendar/test/conversion_test.exs, apps/alchemy_calendar/test/definition_validation_test.exs, apps/alchemy_calendar/test/revision_lock_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13

**App skeleton.** `mix.exs` copies the fixture plugin's, with these differences:
- `app: :alchemy_calendar`
- `env: [plugin_manifest: AlchemyCalendar.Manifest]` and no `mod:`
- `elixirc_paths: elixirc_paths(Mix.env())`, with `["lib", "test/support"]` in `:test` and `["lib"]` otherwise
- deps `{:alchemy_core, in_umbrella: true}` and `{:ecto_sql, "~> 3.15"}`, which is already locked, so `mix.lock` must not change

Create no `lib/` modules. `test_helper.exs` matches the fixture's, with `[:alchemy_calendar]`.

**Fixtures.** `CalendarFixtures` (test support) returns plain attribute maps and never references calendar structs at compile time:
- `valid_attrs/0`: months `[{"Frost", 3}, {"Thaw", 2}, {"Sun", 4}]` (9 days per year); weekdays `["One", "Two", "Three", "Four"]` (cycle 4, so 9 mod 4 ≠ 0); `hours_per_day: 4`, `minutes_per_hour: 10` (40 minutes per day); seasons `[{"Cold", 1, 3}, {"Warm", 4, 7}, {"Cold", 8, 9}]`; holidays `[{"Midsun", 3, 2}]`; `dawn_start: 5`, `day_start: 10`, `dusk_start: 25`, `night_start: 30`.
- `definition/1`: builds the struct at runtime with `apply(Module.concat(["AlchemyCalendar"]), :changeset, ...)` plus `Ecto.Changeset.apply_action!/2` on `struct(Module.concat(["AlchemyCalendar", "Definition"]))`. It sets `world_id: "w-test"` and `revision: 1` directly.
- `errors_on/1`: wraps `traverse_errors`.

**Scenario assertions.**
- **S1** `manifest_test.exs`:
  - `AlchemyCore.PluginLoader.load([:alchemy_calendar])` returns `{:ok, snap}` with `snap.ids == [:calendar]`, no registrations, and `snap.children == [%{id: :calendar, specs: []}]`.
  - The manifest's `contract_version == Alchemy.Plugin.contract_version()`.
  - `Application.spec(:alchemy_calendar, :mod) == nil`.
  - No registered process name starting with `AlchemyCalendar` exists, and the `:ecto_repos` of `:alchemy_calendar` is unset.
  - Release registration: parse root `mix.exs` with `Code.string_to_quoted!`, find the `defp releases` body, `Code.eval_quoted` it, and assert `releases[:alchemy][:applications][:alchemy_calendar] == :load`.
  - `Application.get_env(:alchemy_runtime, :plugins)` is unchanged (`[]`).
- **S2** `migration_test.exs` (fixture sandbox pattern): `Alchemy.Repo.config()[:port]` equals `DB_PORT`; `schema_migrations` contains core baseline `20261204000000` and the calendar version `20261207004600`; `calendar_revisions` exists; its unique index on `(world_id, revision)` exists (query `pg_indexes`).
- **S3**: convert minute 0 with `valid_attrs`: year 1, month 1 `"Frost"`, day 1, `day_of_year` 1, weekday `"One"`/0, season `"Cold"`, holiday `nil`, phase `:night`, hour 0, minute 0. Also convert minute 98, which is day index 2 (`Frost` 3), minute-of-day 18, hour 1, minute 8, phase `:day`, weekday `"Three"`.
- **S4**:
  - Month edge: day index 2 → `Frost` 3, and day index 3 → `Thaw` 1.
  - Season edges: day-of-year 3 is `"Cold"` and 4 is `"Warm"`; 7 is `"Warm"` and 8 is `"Cold"`.
  - Year edge: day index 8 (year 1, `Sun` 4, weekday index 0) → day index 9 (year 2, `Frost` 1, weekday index 1, not 0).
  - Holiday on `Sun` 2 = day index 6 (`day_of_year` 7) returns `"Midsun"`, and day index 5 returns `nil`.
  - `convert(d, -1) == {:error, :negative_instant}`.
- **S5**: for each boundary `b` in dawn/day/dusk/night, the phase at `b - 1` and at `b` (night→dawn→day→dusk→night). Minutes 39 (last minute of day 1) and 40 (day 2, minute 0) are `:night`; day 2 minute 4 is `:night` and minute 5 is `:dawn`.
- **S6**: two converts of the same instant on the same struct are `==`; convert a large instant (e.g. 10_000_007) twice.
- **S7–S11** `definition_validation_test.exs`: each invalid variant of `valid_attrs` passed to `create_revision("w-val", attrs)` returns `{:error, %Ecto.Changeset{}}` with the error key pinned in Global constraints, and `count(calendar_revisions) == 0` afterwards. The variants:
  - zero `hours_per_day`; `minutes_per_hour: -1`; a month with 0 days and one with -2 days (nested `months` `:days`); `months: []`
  - `weekdays: []`
  - a seasons gap (`{1,3},{5,9}`); an overlap (`{1,4},{4,9}`)
  - holiday `{2, 3}` (`Thaw` has 2 days); holiday month 4 (no such month)
  - `dusk_start: 8` (before `day_start` 10, error on `:dusk_start`); `night_start: 40`; `dawn_start: -1`

  A valid `create_revision` returns revision 1 (control).
- **S12** `revision_lock_test.exs`: create, `mark_used`, then `update_revision(rev, %{hours_per_day: 5})` returns `{:error, :revision_in_use}`; `get_revision/2` shows `hours_per_day == 4` and the same `updated_at`. Control: an unused revision updates in place.
- **S13**: create revision 1, convert instants `[0, 98, 359]` and keep the results, `mark_used`. `create_revision` for the same world with `hours_per_day: 5` returns revision 2. Revision 1 reloaded with `get_revision` converts those instants to `==` results, revision 2 differs on at least one, and revision 1's row is unchanged.

Verify that the app is red, that the other apps' suites stay green, and that `mix compile --warnings-as-errors` passes.

### Task 2. Add the manifest, release registration, migration and schema
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** mix.exs, apps/alchemy_calendar/lib/alchemy_calendar/manifest.ex, apps/alchemy_calendar/lib/alchemy_calendar/definition.ex, apps/alchemy_calendar/lib/alchemy_calendar/definition/month.ex, apps/alchemy_calendar/lib/alchemy_calendar/definition/season.ex, apps/alchemy_calendar/lib/alchemy_calendar/definition/holiday.ex, apps/alchemy_calendar/priv/repo/migrations/20261207004600_create_calendar_revisions.exs
**Covers:** S1, S2

- **Manifest.** Implement it exactly as in Interfaces, with `@behaviour Alchemy.Plugin`.
- **Release line.** Add `alchemy_calendar: :load` to the `alchemy` release in root `mix.exs`. That is the only root edit.
- **Migration.** `AlchemyCalendar.Repo.Migrations.CreateCalendarRevisions` creates the table per Storage shape, with `CHECK` constraints `hours_per_day > 0`, `minutes_per_hour > 0` and `revision > 0`, and a unique index on `[:world_id, :revision]`. It is reversible with `change/0`.
- **Schemas.** Field definitions only: `embeds_many` for months, seasons and holidays (`on_replace: :delete`), `{:array, :string}` for weekdays, and `timestamps(type: :utc_datetime_usec)`. Add no validation logic here.

S1 and S2 must be green. Confirm that `mix release alchemy --overwrite` still builds. `release_smoke_test` covers this in the umbrella suite.

### Task 3. Add validation and the revision lock context
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 2
**Files:** apps/alchemy_calendar/lib/alchemy_calendar.ex
**Covers:** S7, S8, S9, S10, S11, S12, S13

Implement `AlchemyCalendar.changeset/2`, the embedded changesets (private functions passed to `cast_embed(..., with:)`), `create_revision/2`, `update_revision/2`, `mark_used/1` and `get_revision/2`, as specified in Global constraints: error keys, guarded cross-field checks, one transaction per write, a `FOR UPDATE` re-read on update, and `unique_constraint(:revision, name: ...)`. `create_revision/2` computes the next revision inside its transaction. S7–S12 must be green. S13's lock half must be green here; its conversion half needs Task 4.

### Task 4. Add the pure conversion module
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 2
**Files:** apps/alchemy_calendar/lib/alchemy_calendar/conversion.ex, apps/alchemy_calendar/lib/alchemy_calendar/moment.ex
**Covers:** S3, S4, S5, S6, S13

Implement `Conversion.convert/2` and the `Moment` struct exactly as in Interfaces and Edge conventions:
- integer arithmetic only, with no floats
- no `Alchemy.Repo`, `DateTime`, `System` or process-dictionary use
- walk `months` with a running total to find month and day
- find the season with the inclusive `start_day..end_day` test
- find the holiday by `{month, day}`
- resolve the phase start-inclusive, with night wrapping

S3–S6 must be green, and S13 must be green once Task 3 has merged. After both wave-3 tasks merge, run the umbrella `mix test`, `mix compile --warnings-as-errors` and `mix format --check-formatted`.
