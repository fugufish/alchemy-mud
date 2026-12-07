# Plan: Calendar definitions and conversion
**Status:** Approved
**Task:** T46 Calendar definitions and conversion (#46)
**PRD:** none — source of truth is issue #46@e83c82d; QA plan `qa-plan.md`@2b25584

## Global constraints

Sources: issue #46 (scope, exclusions, AC1–AC4), the approved `qa-plan.md`@`2b25584` (S1–S13, all automated, none user-facing), and the architect review of the first draft of this plan. There is no PRD, architecture or UX document. Task 1 alone writes the failing tests for all thirteen scenarios. Later tasks may add supporting assertions, but they must not weaken those tests.

**Not user-facing.** No UI, seed data, throwaway accounts, flags, external services or stubs are needed, and there is no sign-off step. Every scenario is an ExUnit test in `apps/alchemy_calendar/test`, or a release-level test run from it (`release_test.exs`, see Release registration and enablement).

**Verified project facts (this worktree, `2b25584`).**
- The umbrella has `alchemy_core`, `alchemy_runtime` and `alchemy_fixture_plugin`. Elixir is 1.20.5 and `mix.lock` pins `postgrex` 0.23.0. `jason` is **not** in `mix.lock`.
- `apps/alchemy_fixture_plugin` is the template. Its `mix.exs` has the umbrella child keys (`build_path`, `config_path`, `deps_path`, `lockfile`), sets `env: [plugin_manifest: Module]` with no `mod:`, and depends on `{:alchemy_core, in_umbrella: true}`. Its `test_helper.exs` calls `Alchemy.TestSupport.setup_database!([app])` through `Module.concat` and `apply/3`, then `ExUnit.start()`.
- `AlchemyCore.PluginLoader.load/1` takes OTP app atoms and returns `{:ok, %{ids, registrations, children}}`. It checks `contract_version` against `Alchemy.Plugin.contract_version/0`.
- `Alchemy.Plugin.Manifest.migrations` defaults to `nil`. In that case `AlchemyCore.Migrator` uses the app's `priv/repo/migrations` and **skips** the plugin if that directory does not exist. `:missing_migrations_dir` is raised only for an explicitly configured path that is missing.
- `Alchemy.TestSupport.setup_database!/1` resolves the given plugin apps through the loader and migrates core plus those apps on `Alchemy.Repo` (SQL sandbox). It sets the sandbox to `:auto` before migrating and to `:manual` afterwards. It raises on a loader or migrator error, and if it raises, the sandbox stays in `:auto`.
- The committed `config :alchemy_runtime, :plugins, []` is asserted by `apps/alchemy_runtime/test/plugin_list_test.exs`. `Alchemy.Release.migrate/0` migrates only `Migrator.configured_plugins()`. Migrations never run at application boot.
- Root `mix.exs` `releases/0` defines `alchemy` (runtime + core) and `alchemy_plugin_fixture` (adds `alchemy_fixture_plugin: :load`). There is no `rel/` directory. `apps/alchemy_runtime/test/release_migrate_test.exs` shows the release-level pattern: `mix release <name> --overwrite` via `System.cmd`, then `bin/<name> eval`, against a recreated local database.
- The root `.formatter.exs` already globs `apps/*/mix.exs` and `apps/*/{lib,test}/**/*.{ex,exs}`.

**Scope.** Build a new library plugin app, `apps/alchemy_calendar`, containing a manifest, one plugin-owned migration, an Ecto schema, a validation/revision context and a pure conversion module. Out of scope: live world clock, rebase, moons, leap rules, area mapping, and any runtime process. The schema must have no column or required field for these. The app has no `mod:`, no children, no registrations, no Repo of its own and no scheduler. It uses `Alchemy.Repo`.

**Release registration and enablement (user decision).**
- **Ship it.** Task 2 adds exactly one line to root `mix.exs`: `alchemy_calendar: :load` in the `alchemy` release's `applications`, after `alchemy_core`. That ships the app and its `priv/repo/migrations` without starting anything. Keep it to that single line so a conflict with sibling worktrees (T42/T43/T52/T55/T6) is a trivial line-union.
- **Off by default.** The committed `config :alchemy_runtime, :plugins, []` stays unchanged, so `plugin_list_test.exs` stays valid.
- **Enable at runtime.** AC1's "configured plugin" means `:alchemy_runtime, :plugins` contains `:alchemy_calendar` at runtime. In tests, that is `Application.put_env(:alchemy_runtime, :plugins, [:alchemy_calendar])`, exactly as `release_migrate_test.exs` does for the fixture plugin.
- **No `ALCHEMY_PLUGINS` here.** Do not add `ALCHEMY_PLUGINS` and do not touch `config/runtime.exs`: issue #53 ("Prod composition and smoke") owns both. The only shared-config edit in this task is the release line above. Array storage needs no `config/config.exs` edit.
- **Deploy step.** Migrations never run at boot. With the plugin enabled, run `bin/alchemy eval "Alchemy.Release.migrate()"` before `bin/alchemy start`. Document this in a new plugin-local `apps/alchemy_calendar/README.md`, not the shared root README:
  - what the plugin provides, and that it starts no processes
  - how to enable it through `:alchemy_runtime, :plugins` (`ALCHEMY_PLUGINS` will arrive with #53)
  - the migrate-before-start step

Rejected: adding `ALCHEMY_PLUGINS` parsing in this task. It would collide with #53's semantics in the same shared file.

**Storage shape (decision).** Use one table, `calendar_revisions`, with one row per `(world_id, revision)`. Store list-valued fields as **Postgres arrays, not JSONB**:

| Column | Type | Notes |
|---|---|---|
| `id` | bigserial PK | |
| `world_id` | `text` not null | Opaque. Must be valid UTF-8 (`String.valid?/1`), not blank (empty or only whitespace), and ≤ 255 bytes. Stored **verbatim, not trimmed**, and never parsed. |
| `revision` | `integer` not null | ≥ 1, assigned by the context. Unique index `(world_id, revision)`. |
| `hours_per_day`, `minutes_per_hour` | `integer` not null | DB `CHECK (> 0)` as a backstop. |
| `month_names` `text[]`, `month_days` `integer[]` | not null, no default | Parallel arrays in month order. |
| `weekdays` | `text[]` not null, no default | Ordered cycle. |
| `season_names` `text[]`, `season_start_days` `integer[]`, `season_end_days` `integer[]` | not null default `'{}'` | Parallel, sorted by start day. |
| `holiday_names` `text[]`, `holiday_months` `integer[]`, `holiday_days` `integer[]` | not null default `'{}'` | Parallel. |
| `dawn_start`, `day_start`, `dusk_start`, `night_start` | `integer` not null | Minute-of-day. |
| `used_at` | `utc_datetime_usec` null | Revision lock. See below. |
| `inserted_at`, `updated_at` | `utc_datetime_usec` | |

Rejected: JSONB with `embeds_many`. Postgrex and `ecto_sql` pick their JSON library through `Application.compile_env(:postgrex, :json_library, Jason)`, and `jason` is not a dependency. Using JSONB would mean adding `config :postgrex, :json_library, JSON` to the shared `config/config.exs` and force-recompiling `postgrex` and `ecto_sql` in every checkout, in CI and in release builds. I could not verify that this recompile happens automatically. Arrays need no JSON library and no shared-config edit. Also rejected: separate child tables, which add multi-row writes and orphan risk without any query need.

**In-memory shape.** `AlchemyCalendar.Definition` has the stored array fields above plus three **virtual** fields: `months` (`[%Month{name, days}]`), `seasons` (`[%Season{name, start_day, end_day}]`) and `holidays` (`[%Holiday{name, month, day}]`). `Month`, `Season` and `Holiday` are plain structs, not Ecto schemas. `Definition.hydrate/1` builds the virtual lists from the arrays. `Definition.to_storage/1` turns the virtual lists back into array-field values. Both are pure. `hydrate/1` raises `ArgumentError` if a group of parallel arrays has unequal lengths. Such a row is corrupt, so failing loudly is correct. Conversion reads only the virtual lists plus `weekdays`, `hours_per_day`, `minutes_per_hour`, the phase fields, `world_id` and `revision`. Every context read returns a hydrated struct.

**Accepted input shapes (decision).** The `attrs` passed to `create_revision/2` and `update_revision/2` is a map with atom or string keys (not mixed in one map). Its lists accept:
- `months`: `{name, days}` tuples, or maps with atom or string keys `name` and `days`
- `seasons`: `{name, start_day, end_day}` tuples, or maps with keys `name`, `start_day` and `end_day`
- `holidays`: `{name, month, day}` tuples, or maps with keys `name`, `month` and `day`
- `weekdays`: a list of strings

Task 3 normalizes each entry into its struct before validation. An entry with any other shape is a field error on that list (`:months`, `:seasons` or `:holidays`) with `index:` metadata. Integers must be integers; strings are not coerced to numbers. List fields are therefore never passed through `cast/3` or `Ecto.Type.cast`, because `{:array, :integer}` casting would turn `"1"` into `1`. Task 3 normalizes entries into structs, checks `is_integer/1` and `is_binary/1` itself, and writes the array fields with `put_change/3` from `Definition.to_storage/1`. Only the scalar fields go through `cast/3`. Even there, a string such as `"4"` for `hours_per_day` is rejected: check the raw param with `is_integer/1` before casting.

**Edge conventions (decision).**
- **Calendar origin.** Game minute 0 is year 1, month 1, day 1, 00:00, and its weekday is `weekdays[0]`. Years, months and days are 1-based. `hour`, `minute` and the weekday index are 0-based.
- **Fixed year.** `days_per_year = sum(month.days)`. Let `minutes_per_day = hours_per_day * minutes_per_hour` and `day_index = div(instant, minutes_per_day)`. Then `year = div(day_index, days_per_year) + 1`, `day_of_year = rem(day_index, days_per_year) + 1`, and the weekday is `rem(day_index, length(weekdays))`. The weekday therefore never resets at a year boundary.
- **Seasons are day-of-year ranges, inclusive at both ends** (`start_day..end_day`, 1-based). They do not wrap. A season spanning the new year is written as two ranges with the same name. `seasons` may be `[]`, in which case conversion returns `season: nil`. Otherwise the ranges sorted by `start_day` must exactly tile `1..days_per_year`: the first starts at 1, each next `start_day` is the previous `end_day + 1`, and the last ends at `days_per_year`. Each range needs `1 ≤ start_day ≤ end_day ≤ days_per_year`. They are stored sorted.
- **Phases are start-inclusive, end-exclusive minute-of-day boundaries.** Validation requires `0 ≤ dawn_start < day_start < dusk_start < night_start ≤ minutes_per_day - 1`. Resolution:
  - `:dawn` if `dawn_start ≤ m < day_start`
  - `:day` if `day_start ≤ m < dusk_start`
  - `:dusk` if `dusk_start ≤ m < night_start`
  - otherwise `:night`, which wraps from `night_start` through midnight to `dawn_start - 1`.
- **Holidays** are fixed `{month, day}`. The month is a 1-based index into `months`, and `1 ≤ day ≤ months[month].days`. Two holidays on the same `{month, day}` are **rejected**, so conversion returns at most one name. Names are nonblank.
- Month and weekday names are nonblank strings. Duplicate weekday or month names are allowed: they are labels, not keys.

**Field-specific errors (decision).** Errors live on the changeset, read with `Ecto.Changeset.traverse_errors/2`. List-entry errors use the list's key and carry `index:` (0-based) and, where relevant, `field:` in the error options. Pin these:

| Invalid input | Error location |
|---|---|
| `hours_per_day` ≤ 0 | `:hours_per_day` |
| `minutes_per_hour` ≤ 0 | `:minutes_per_hour` |
| empty `months` | `:months` |
| a month's `days` ≤ 0 | `:months`, opts `index: i, field: :days` |
| empty `weekdays` | `:weekdays` |
| season gap, overlap or out of range | `:seasons` |
| impossible holiday date | `:holidays`, opts `index: i` |
| duplicate holiday date | `:holidays`, opts `index: i` (the later entry) |
| out-of-range phase boundary | that boundary's field, e.g. `:dusk_start` |
| ordering violation | the first field that is not greater than its predecessor, e.g. `:dusk_start` when `dusk_start ≤ day_start` |
| `world_id` invalid | `:world_id` |

Cross-field checks (seasons, holidays, phase range) run only when the fields they depend on are valid. That avoids cascades of misleading errors.

**"Used" marking (decision).** `used_at` is nil until `AlchemyCalendar.mark_used/1` sets it. That call is a single `Repo.update_all` of `used_at = now()` `WHERE id = ? AND used_at IS NULL`, using `select:` to return the updated row. It does not touch `updated_at`. If the update returns `{1, [row]}`, return the hydrated row. If it returns `{0, _}`, re-read by `id`. An existing row means it was already used: return it hydrated and unchanged, with the same `used_at` and `updated_at`. A missing row returns `{:error, :not_found}`. Marking an already-used revision is therefore idempotent. It works standalone or inside a caller's `Repo.transaction`. It is the hook the later live-clock feature will call. Tests use it to simulate use (S12/S13). Rejected: deriving "used" from a clock or world table, which do not exist yet.

**Note for the next feature (live clock).** The live clock must call `mark_used/1` inside the same transaction that first commits clock state referencing a revision. Otherwise a concurrent `update_revision/2` can edit a revision that a committed clock already uses.

**Revision lock (decision).** `update_revision/2` runs inside `Repo.transaction/1`. It re-reads the row `FOR UPDATE` by `id`, which does not trust the caller's struct. Then:
- If the row's `used_at` is set, it calls `Repo.rollback(:revision_in_use)`, so the transaction returns `{:error, :revision_in_use}` and writes nothing.
- A missing row calls `Repo.rollback(:not_found)`.
- A changeset error calls `Repo.rollback(changeset)`.

An unused revision can be edited in place, through the same validation. `world_id`, `revision` and `used_at` are never cast. `create_revision/2` runs in one transaction and creates the next revision number for the world (`max + 1`, or 1), whether or not earlier revisions are used. A concurrent create that races on the unique index returns `{:error, changeset}` with an error on `:revision`. The index name is `:calendar_revisions_world_id_revision_index`, written explicitly in both the migration (`unique_index(..., name:)`) and `unique_constraint(:revision, name:)`. Existing rows are never touched by create.

**Interfaces (pin before Task 1).**

| Interface | Contract |
|---|---|
| `AlchemyCalendar.Manifest.manifest/0` | `%Alchemy.Plugin.Manifest{id: :calendar, version: "0.1.0", contract_version: Alchemy.Plugin.contract_version()}`. `requires`, `registrations` and `children` are empty, and `migrations` stays `nil`. |
| `AlchemyCalendar.Definition` | Ecto schema `calendar_revisions` with the stored fields, plus virtual `months`, `seasons` and `holidays` (`virtual: true`, type `{:array, :any}`, default `[]`). Also defines `hydrate/1` and `to_storage/1`. `AlchemyCalendar.Definition.Month`, `.Season` and `.Holiday` are plain `defstruct`s. |
| `AlchemyCalendar.changeset(definition, attrs)` | Normalizes the input shapes, validates the non-identity fields, and puts the storage arrays (create and in-place update). |
| `AlchemyCalendar.create_revision(world_id, attrs)` | `{:ok, %Definition{revision: n}}` (hydrated) or `{:error, %Ecto.Changeset{}}`. Transactional: one row or none. |
| `AlchemyCalendar.update_revision(%Definition{}, attrs)` | `{:ok, %Definition{}}`, `{:error, %Ecto.Changeset{}}`, `{:error, :revision_in_use}`, or `{:error, :not_found}`. |
| `AlchemyCalendar.mark_used(%Definition{})` | `{:ok, %Definition{used_at: %DateTime{}}}` (hydrated) or `{:error, :not_found}`. `updated_at` is unchanged. A repeat call returns the same `used_at`. |
| `AlchemyCalendar.get_revision(world_id, revision)` | A hydrated `%Definition{}` or `nil`. |
| `AlchemyCalendar.Conversion.convert(%Definition{}, instant)` | Pure. It does not read the Repo, the clock or process state. Returns `{:ok, %AlchemyCalendar.Moment{}}`, `{:error, :negative_instant}` for a negative integer, or `{:error, :invalid_instant}` for a non-integer (float, string, nil). Assumes a hydrated definition that passed `changeset/2`. |
| `%AlchemyCalendar.Moment{}` | Exactly these fields: `instant`, `world_id`, `revision`, `year`, `month` (1-based index), `month_name`, `day` (1-based), `day_of_year` (1-based), `weekday` (name), `weekday_index` (0-based), `season` (name or `nil`), `holiday` (name or `nil`), `phase` (`:dawn` / `:day` / `:dusk` / `:night`), `hour` (0-based), `minute` (0-based), and `minute_of_day`. |

**Test discipline.**
- All DB tests are `async: false` and check out `Alchemy.Repo` from the sandbox in `setup`. Conversion-only tests may be `async: true`. The exception is `release_test.exs`, which does **not** check out the sandbox: it uses its own short-lived `Postgrex` connections to a separate database.
- `release_test.exs` and `apps/alchemy_runtime/test/release_smoke_test.exs` both write `_build/prod/rel/alchemy`, so they must never run at the same time. Both are `async: false`, and the umbrella `mix test` runs app suites one after another. Do not run the `alchemy_runtime` and `alchemy_calendar` suites in parallel OS processes, for example two concurrent `mix test` invocations or a parallel QA split.
- Tests and support must reach not-yet-written modules through `Module.concat`, `struct/2` and `apply/3`, so that `mix compile --warnings-as-errors` stays clean in `:test` and `:prod`.
- The app's `test_helper.exs` must still reach `ExUnit.start()` when the manifest module or migration does not exist yet, so each test fails individually for its own reason. Wrap `setup_database!` in `try/rescue`, and match on the exception:
- Re-raise environment-safety failures and stop the suite. These are a `RuntimeError` whose message is `"refusing non-local database host"` or `"Alchemy.Repo pool must be Ecto.Adapters.SQL.Sandbox"`.
- Warn and continue only for the expected "not built yet" failures: an `AlchemyCore.Migrator.Error` whose reason is `{:plugin_load, _}` (missing or undefined manifest module). Print it with `IO.warn` and set `Ecto.Adapters.SQL.Sandbox.mode(Alchemy.Repo, :manual)` explicitly.
- Re-raise anything else.

A missing migration directory needs no rescue, because the default source is skipped.
- Run from the worktree with `.env.worktree` sourced: `mix test` in `apps/alchemy_calendar`, the umbrella `mix test`, `mix compile --warnings-as-errors`, and `mix format --check-formatted`. Never hard-code `DB_PORT`.
- The pre-PR QA run of `mix test` is the controller's later `qa` dispatch.

**Key assumption tests.** S4 converts across a year boundary with `days_per_year` not divisible by the weekday cycle length, which proves the weekday does not reset. S5 converts at `night_start - 1`, `night_start`, `minutes_per_day - 1`, the next day's minute 0, and `dawn_start - 1`/`dawn_start`, which proves midnight wrap. S7–S11 assert that `count(calendar_revisions) == 0` after each rejection.

## Waves

Three waves. Wave 1 (Task 1) writes every failing test, the app's `mix.exs` and its test support. Wave 2 (Task 2) adds the manifest, release line, migration and the `Definition` struct with `hydrate/1` and `to_storage/1`, which makes S1/S2 green. Wave 3 runs Task 3 (validation and revision context) and Task 4 (pure conversion) in parallel. They share no files and depend only on Task 2. Conversion fixtures build structs directly, never through `changeset/2`. Task 4 is done when S3–S6 pass, and Task 3 is done when S7–S12 pass. S13 needs both and goes green only after both merge. The wave-3 merge runs the full suite.

### Task 1. Write failing tests for S1–S13 and the app skeleton
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_calendar/mix.exs, apps/alchemy_calendar/test/test_helper.exs, apps/alchemy_calendar/test/support/calendar_fixtures.ex, apps/alchemy_calendar/test/manifest_test.exs, apps/alchemy_calendar/test/migration_test.exs, apps/alchemy_calendar/test/release_test.exs, apps/alchemy_calendar/test/conversion_test.exs, apps/alchemy_calendar/test/definition_validation_test.exs, apps/alchemy_calendar/test/revision_lock_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13

**App skeleton.** `mix.exs` copies the fixture plugin's, with these differences:
- `app: :alchemy_calendar`
- `env: [plugin_manifest: AlchemyCalendar.Manifest]` and no `mod:`
- `elixirc_paths: elixirc_paths(Mix.env())`, with `["lib", "test/support"]` in `:test` and `["lib"]` otherwise
- deps `{:alchemy_core, in_umbrella: true}` and `{:ecto_sql, "~> 3.15"}`, which is already locked, so `mix.lock` must not change

Create no `lib/` modules. `test_helper.exs` follows the rescue pattern in Test discipline, with `[:alchemy_calendar]`.

**Fixtures.** `CalendarFixtures` (test support) never references calendar structs at compile time.
- `valid_attrs/0` returns map-form input:
  - months `[{"Frost", 3}, {"Thaw", 2}, {"Sun", 4}]`, so 9 days per year
  - weekdays `["One", "Two", "Three", "Four"]`, a cycle of 4, so 9 mod 4 ≠ 0
  - `hours_per_day: 4`, `minutes_per_hour: 10`, so 40 minutes per day
  - seasons `[{"Cold", 1, 3}, {"Warm", 4, 7}, {"Cold", 8, 9}]`
  - holidays `[{"Midsun", 3, 2}]`
  - `dawn_start: 5`, `day_start: 10`, `dusk_start: 25`, `night_start: 30`
- `definition/1` takes overrides and builds a conversion-ready struct **directly, without `changeset/2`**: `struct(Module.concat(["AlchemyCalendar", "Definition"]), ...)`. Its `months`, `seasons` and `holidays` lists are built with `struct/2` on `Definition.Month`, `.Season` and `.Holiday`. It sets `world_id: "w-test"` and `revision: 1`. Conversion tests use only this, so Task 4 does not depend on Task 3.
- `errors_on/1` wraps `traverse_errors` and keeps the error opts.
- `revision_count/0` runs `SELECT count(*) FROM calendar_revisions`.

**Scenario assertions.**
- **S1** `manifest_test.exs`:
  - `AlchemyCore.PluginLoader.load([:alchemy_calendar])` returns `{:ok, snap}` with `snap.ids == [:calendar]`, no registrations, and `snap.children == [%{id: :calendar, specs: []}]`.
  - The manifest's `contract_version == Alchemy.Plugin.contract_version()`.
  - `Application.spec(:alchemy_calendar, :mod) == []`, meaning no application callback.
  - No registered process name starting with `AlchemyCalendar` exists, and the `:ecto_repos` of `:alchemy_calendar` is unset.
  - Release registration: parse root `mix.exs` with `Code.string_to_quoted!`, find the `defp releases` body, `Code.eval_quoted` it, and assert `releases[:alchemy][:applications][:alchemy_calendar] == :load`.
  - `Application.get_env(:alchemy_runtime, :plugins) == []`.
  - Release-level coverage is in `release_test.exs` (S1/S2 release check below).
- **S2** `migration_test.exs` (fixture sandbox pattern):
  - `Alchemy.Repo.config()[:port]` equals `DB_PORT`.
  - `schema_migrations` contains core baseline `20261204000000` and the calendar version `20261207004600`.
  - `calendar_revisions` exists, and its unique index on `(world_id, revision)` exists (query `pg_indexes`).
- **S1/S2 release check** `release_test.exs`: a copy of `apps/alchemy_runtime/test/release_migrate_test.exs`'s structure (`async: false`, `@moduletag timeout: 300_000`, `refuse_remote!`, `recreate_database!`, `quote_ident`), with these values:
  - no sandbox checkout, and never run concurrently with `release_smoke_test` (see Test discipline)
  - release `alchemy`, binary `_build/prod/rel/alchemy/bin/alchemy`
  - database `alchemy_calendar_release`
  - `RELEASE_NODE` `alchemy_calendar_release_<DB_PORT>`
  - the same `MIX_ENV=prod` and DB env list. `MUD_PORT` is inherited from the parent env because `runtime.exs` requires it, and `DB_PORT` is never hard-coded.

  Run `mix release alchemy --overwrite` from the umbrella root. Then `bin/alchemy eval` an expression that does the following, never boots the application and never binds `MUD_PORT`:
  1. `Application.load(:alchemy_runtime)`
  2. `Application.put_env(:alchemy_runtime, :plugins, [:alchemy_calendar])`
  3. `Alchemy.Release.migrate()`
  4. Collect `AlchemyCore.PluginLoader.load(AlchemyCore.Migrator.configured_plugins())`, `AlchemyCore.Migrator.sources(...)`, `Alchemy.Release.migrations()`, `Application.spec(:alchemy_calendar, :mod)`, `Process.whereis(Alchemy.Repo)`, and the registered names that start with `AlchemyCalendar`.
  5. Print the collected values as `CALENDAR:` + Base64 of `term_to_binary`.

  Then assert:
  - The loader snapshot has `:calendar` in `ids` with `%{id: :calendar, specs: []}` in `children`, and no `:calendar`-owned registrations.
  - The `:calendar` migration source path matches `~r{_build/prod/rel/alchemy/lib/alchemy_calendar-[^/]+/priv/repo/migrations\z}`.
  - `20261207004600` is `:up` with owner `:calendar`, and the core baseline is `:up`.
  - `mod == []`, `Process.whereis(Alchemy.Repo) == nil` after migrate (`with_repo` stopped its temporary repo), and no `AlchemyCalendar*` registered names. Together these mean no new Repo or scheduler.
  - From the test process, a short-lived `Postgrex` connection to `alchemy_calendar_release` finds `to_regclass('calendar_revisions')` non-null.

  This test is red until Task 2 adds the release line, the manifest and the migration.
- **S3**: convert minute 0 with `definition()`: year 1, month 1 `"Frost"`, day 1, `day_of_year` 1, weekday `"One"`/0, season `"Cold"`, holiday `nil`, phase `:night`, hour 0, minute 0. Convert minute 98: day index 2 (`Frost` 3), minute-of-day 18, hour 1, minute 8, phase `:day`, weekday `"Three"`. With `definition(seasons: [])`, minute 0 has `season: nil`.
- **S4**:
  - Month edge: day index 2 → `Frost` 3, and day index 3 → `Thaw` 1.
  - Season edges: day-of-year 3 is `"Cold"` and 4 is `"Warm"`; 7 is `"Warm"` and 8 is `"Cold"`.
  - Year edge: day index 8 (year 1, `Sun` 4, weekday index 0) → day index 9 (year 2, `Frost` 1, weekday index 1, not 0).
  - Holiday on `Sun` 2 = day index 6 (`day_of_year` 7) returns `"Midsun"`, and day index 5 returns `nil`.
  - `convert(d, -1) == {:error, :negative_instant}`.
  - `convert(d, 1.5)`, `convert(d, "1")` and `convert(d, nil)` each return `{:error, :invalid_instant}`.
- **S5**: for each boundary `b` in dawn/day/dusk/night, the phase at `b - 1` and at `b` (night→dawn→day→dusk→night). Minutes 39 (last minute of day 1) and 40 (day 2, minute 0) are `:night`; minute 44 is `:night` and 45 is `:dawn`.
- **S6**: two converts of the same instant on the same struct are `==`; convert a large instant (e.g. 10_000_007) twice.
- **S7–S11** `definition_validation_test.exs`: each invalid variant of `valid_attrs` passed to `create_revision("w-val", attrs)` returns `{:error, %Ecto.Changeset{}}` with the error location pinned in Global constraints, and `revision_count() == 0` afterwards. The variants:
  - zero `hours_per_day`; `minutes_per_hour: -1`; two separate cases, each with exactly one invalid month in the middle: `Thaw` with 0 days, then `Thaw` with -2 days. Each has exactly one `:months` error, with `index: 1, field: :days`; `months: []`; integer-as-string inputs `hours_per_day: "4"` (on `:hours_per_day`) and a month `{"Thaw", "2"}` (on `:months`, `index: 1`), which prove there is no coercion
  - `weekdays: []`
  - a seasons gap (`{1,3},{5,9}`); an overlap (`{1,4},{4,9}`)
  - holiday `{2, 3}` (`Thaw` has 2 days); holiday month 4 (no such month); two holidays on `{3, 2}` (rejected, `index: 1`)
  - `dusk_start: 8` (before `day_start` 10, error on `:dusk_start`); `night_start: 40`; `dawn_start: -1`

  Controls: a valid `create_revision` with tuple input returns revision 1; the same with map/string-key input succeeds for another world; `seasons: []` is accepted.

  World ID cases:
  - `" w-pad "` is stored verbatim. `get_revision(" w-pad ", 1)` finds it, and `get_revision("w-pad", 1)` returns `nil`.
  - `"   "`, a 256-byte ID and the invalid UTF-8 `<<0xFF>>` are each rejected on `:world_id` with no row.

  `hydrate/1` on a struct with `month_names` and `month_days` of unequal length raises `ArgumentError`. Build that struct with `struct/2`; no DB is needed.
- **S12** `revision_lock_test.exs`:
  1. Create a revision and record its `updated_at`.
  2. `mark_used`. Assert `used_at` is set and `updated_at` is unchanged. Call `mark_used` again, on both the returned struct and the original unused struct. Each returns `{:ok, d}` with the **same** `used_at` and `updated_at`. `mark_used` on a struct whose row was deleted returns `{:error, :not_found}`.
  3. `update_revision(rev, %{hours_per_day: 5})` returns `{:error, :revision_in_use}`. The same call with a stale struct whose `used_at` is nil also returns it.
  4. `get_revision/2` shows `hours_per_day == 4` and the original `updated_at`.

  Control: an unused revision updates in place.
- **S13**:
  1. Create revision 1, convert instants `[0, 98, 359]`, keep the results, then `mark_used`.
  2. `create_revision` for the same world with `hours_per_day: 5` returns revision 2.
  3. Revision 1 reloaded with `get_revision` converts those instants to `==` results. Revision 2's results differ on at least one. Revision 1's row is unchanged.

Verify that each test fails for its own reason (missing module, missing table, wrong value) rather than from a crash in `test_helper`, that the other apps' suites stay green, and that `mix compile --warnings-as-errors` passes.

### Task 2. Add the manifest, release registration, migration and schema
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** mix.exs, apps/alchemy_calendar/lib/alchemy_calendar/manifest.ex, apps/alchemy_calendar/lib/alchemy_calendar/definition.ex, apps/alchemy_calendar/lib/alchemy_calendar/definition/month.ex, apps/alchemy_calendar/lib/alchemy_calendar/definition/season.ex, apps/alchemy_calendar/lib/alchemy_calendar/definition/holiday.ex, apps/alchemy_calendar/priv/repo/migrations/20261207004600_create_calendar_revisions.exs, apps/alchemy_calendar/README.md
**Covers:** S1, S2

- **Manifest.** Implement it exactly as in Interfaces, with `@behaviour Alchemy.Plugin`.
- **Release line.** Add `alchemy_calendar: :load` to the `alchemy` release in root `mix.exs`. That is the only shared-file edit. Do not edit `config/config.exs`, `config/runtime.exs` or the root `README.md`.
- **Plugin README.** Write `apps/alchemy_calendar/README.md` as described in Release registration and enablement. Keep it short.
- **Migration.** `AlchemyCalendar.Repo.Migrations.CreateCalendarRevisions` creates the table per Storage shape, with migration types `{:array, :text}` and `{:array, :integer}`. Only the season and holiday arrays get `default: fragment("'{}'")`; month and weekday arrays have no default. Add `CHECK` constraints `hours_per_day > 0`, `minutes_per_hour > 0` and `revision > 0`, and a unique index on `[:world_id, :revision]` named `:calendar_revisions_world_id_revision_index`. It is reversible with `change/0`.
- **Schema.** Stored array fields as `{:array, :string}` and `{:array, :integer}`, virtual `months`/`seasons`/`holidays`, and `timestamps(type: :utc_datetime_usec)`. Implement the pure `hydrate/1` and `to_storage/1` round trip, with no validation logic. `hydrate/1` raises `ArgumentError` on parallel arrays of unequal length.

S1 and S2 must be green, including `release_test.exs`, which builds the `alchemy` release and migrates with the plugin enabled at runtime. `release_smoke_test` in `alchemy_runtime` must stay green with the extra `:load` app.

### Task 3. Add validation and the revision lock context
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 2
**Files:** apps/alchemy_calendar/lib/alchemy_calendar.ex
**Covers:** S7, S8, S9, S10, S11, S12, S13

Implement `AlchemyCalendar.changeset/2`, `create_revision/2`, `update_revision/2`, `mark_used/1` and `get_revision/2`, as specified in Global constraints:
- normalize the input shapes into structs before validating, and use `to_storage/1` to put the array fields
- use the pinned error locations and opts, with guarded cross-field checks
- one transaction per write, with `Repo.rollback/1` for `:revision_in_use`, `:not_found` and changeset errors
- a `FOR UPDATE` re-read on update
- `mark_used/1` through `update_all` with `select:`, leaving `updated_at` alone, with the `{0, _}` re-read for idempotence and `:not_found`
- `unique_constraint(:revision, name: :calendar_revisions_world_id_revision_index)`
- list fields normalized and checked with `is_integer/1` and `is_binary/1`, then written with `put_change/3`; never `cast` them
- `world_id` stored verbatim (no trimming)
- hydrate every returned struct

Task 3 is done when S7–S12 pass. S13 passes only once Task 4 has also merged.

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
- read only the virtual lists and scalar fields
- walk `months` with a running total to find month and day
- find the season with the inclusive `start_day..end_day` test, `nil` when `seasons == []`
- find the holiday by `{month, day}`
- resolve the phase start-inclusive, with night wrapping

Task 4 is done when S3–S6 pass, using the direct-struct fixtures. S13 passes only once Task 3 has also merged. After both wave-3 tasks merge, run the umbrella `mix test`, `mix compile --warnings-as-errors` and `mix format --check-formatted`.
