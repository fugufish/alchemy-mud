# Plan: Durable world clock
**Status:** Draft
**Task:** T48 Durable world clock (#48)
**PRD:** none — source of truth is issue #48@04ad524; approved `qa-plan.md`@75b0094
**User-visible:** no — plugin API and admin operations only; S1–S14 are automated

## Global constraints

**Sources and scope.** Issue #48 supplies AC1–AC5. The user-approved issue comment states: "Default rate/epoch: one game minute per real second; game instant zero is day one of each world's configurable calendar epoch. Both remain configurable per world." It also states: "Offline policy: game time advances while offline (UTC-anchor advancement; backward UTC jumps clamp elapsed to zero and are reported; large forward jumps are reported for review)." The approved QA plan defines S1–S14. There is no PRD, brief, UX document, or user-facing sign-off scenario in this folder. Do not silently extend the issue scope. Task 1 alone writes failing tests for **all S1–S14** before implementation; subsequent tasks preserve those assertions. No seed data, test accounts, UI flags, external services, or manual sign-off are needed.

**Verified project facts.** T46's `AlchemyCalendar.Definition` stores `(world_id, revision)` with `used_at`; `AlchemyCalendar.get_revision/2`, `mark_used/1`, and `Conversion.convert/2` already exist. `Conversion.convert/2` maps game minute zero to year 1, month 1, day 1 and returns `AlchemyCalendar.Moment` with weekday, season and phase. The calendar manifest has no children yet; plugin migrations live under `apps/alchemy_calendar/priv/repo/migrations`, use `Alchemy.Repo`, and are run explicitly before boot. `Alchemy.Plugin.Manifest.children` is supervised by `AlchemyCore.PluginSupervisor` when the plugin is configured. Core's tick scheduler has a monotonic cadence and resettable tick count; its count is **only an input to transition checks**, never the durable time source. The release already ships `alchemy_calendar: :load` and the plugin is off by default.

**Architectural assumptions to verify in Task 1.** A configured epoch means the first day of a positive calendar year; represent it as `epoch_year` (default 1). Represent the approved default rate of one game minute per real second as positive rational `rate_numerator/rate_denominator` with default `1/1`, so rates below one are possible without floats. Clock storage and the plugin worker are single-node for this task; concurrent administrative commands must still serialize per world. No implicit world, epoch, or revision creation is allowed: `start_world/3` requires an existing calendar revision and explicit creation of the clock row; `now/1` and restart recovery never create one.

**Storage decision.** Add plugin-owned `world_clocks`, keyed uniquely by opaque `world_id`, with `instant_minutes` (nonnegative bigint), `anchor_utc` (`utc_datetime_usec`), `revision` (positive integer), `epoch_year` (positive integer), positive bigint `rate_numerator` and `rate_denominator`, `paused` (boolean), timestamps and a foreign key or equivalent transaction-checked reference to the selected `(world_id, revision)` in `calendar_revisions`. If a composite foreign key is awkward in Ecto, use a migration-level composite foreign key and an explicit locked revision read in writes. `instant_minutes` is the integer value at the saved UTC anchor. Running calculations retain the monotonic baseline in memory; floor rational elapsed game minutes only when forming a view or committing a new anchor. Validate against bigint overflow and invalid inputs before writing.

**Clock and process model.** Declare a plugin-owned supervisor child through `AlchemyCalendar.Manifest`; it owns a registry and dynamic supervisor for one `GenServer` per explicitly started or restored world. A worker loads its existing row on start, uses injected `monotonic_now` and `utc_now` functions, applies offline UTC elapsed once, commits the new anchor transactionally, and resets its monotonic baseline. An unknown world returns `{:error, :unknown_world}` without child or row creation. A storage read/write failure returns `{:error, {:storage, reason}}`; it must not fall back to epoch zero. Registry/start races resolve through the unique world key and a locked row read. The process is a cache and serialization boundary, not the source of durable truth. A restart rehydrates from Postgres. Worker lifetime and scheduler tick count must not change the math.

**Time invariants.** Running elapsed time uses only the injectable monotonic source, never UTC or tick count. Restart/offline elapsed uses only the injectable UTC source. For `delta_utc < 0`, apply zero elapsed, preserve the saved game instant and report a backward jump; set the new UTC anchor to the observed UTC (the clamp) before starting the monotonic baseline. For a forward jump above `:large_forward_utc_seconds` (explicit positive config; choose and document a default such as 86_400 seconds), apply the **full** elapsed under the approved offline policy and report the anomaly with world ID and elapsed interval. Report anomalies through Logger and telemetry; do not log a normal restart. A paused clock saves/reports no game advancement but reanchors UTC on restart. Running reads are nondecreasing for a worker, except explicit `set_time` may move backward and must reset the baseline. Scheduler delivery, skip, delay or tick-count reset may cause transition checks, never change `now/1`'s computed instant.

**API and atomicity.** Expose `AlchemyCalendar.WorldClock.start_world(world_id, revision, opts \\ [])`, `now(world_id)`, `set_time(world_id, instant)`, `pause(world_id)`, `resume(world_id)`, `set_rate(world_id, {numerator, denominator})`, and `rebase(world_id, revision)`; successful operations return `{:ok, %AlchemyCalendar.WorldClock.View{instant: integer, moment: %AlchemyCalendar.Moment{}, revision: integer, rate: {integer, integer}, paused: boolean}}`. The view's instant, selected revision and converted fields must come from one serialized state snapshot. `epoch_year` shifts the displayed Moment year by `epoch_year - 1` while instant zero remains the first day of that epoch; weekday/season/phase follow T46 conversion unchanged. `start_world/3` accepts `epoch_year:` and `rate:` overrides; defaults apply only to that world. Admin errors are explicit validation errors and leave all fields unchanged. Admin writes use `Ecto.Multi` or `Repo.transaction`, lock the clock row, validate the target revision belongs to the world, mark that revision used via T46's `mark_used/1` mechanism **within the same transaction**, update state plus UTC anchor, and only then publish the new in-memory baseline. If T46's public `mark_used/1` nests a transaction or bypasses the row lock, add a narrowly scoped transactional helper there; never mark a revision on a failed rebase. The old revision remains immutable. `pause` and `resume` reject an already paused/running state; rebase is explicit and never edits a definition in place.

**Failure tests and operations.** Inject both clock sources at worker startup and in tests. Test source separation by independently advancing each fake clock; use no real sleeps. Inject a transaction failure after a staged anchor/state change to prove rollback and unchanged subsequent `now/1`; after a failed write, reload or retain the last committed worker state. Configure `:large_forward_utc_seconds` in the plugin's application config, validate it as a positive integer, and include world ID, observed delta, threshold and direction in anomaly telemetry metadata/Logger fields. Use `mix test` for the full suite; run the approved QA gate before PR. No core scheduler modification, global config edit, release registration edit, new dependency, new Repo, or automatic migration at boot is planned. Document the migrate-before-start step in the plugin README.

**Rejected alternatives.** Tick-derived time loses continuity on restart and skipped ticks. A single global worker makes unrelated worlds contend. Per-read UTC calculation while running violates the monotonic source requirement. Floating-point rates accumulate drift. Automatic world/epoch creation masks missing data. A separate calendar plugin duplicates T46's revision and conversion logic.

## Waves

| Wave | Tasks | Gate |
| --- | --- | --- |
| 1 | 1 | All S1–S14 tests exist and fail for the intended missing behavior. |
| 2 | 2 | Migration, schema and manifest support explicit world-clock state. |
| 3 | 3 | Pure deterministic clock arithmetic passes its focused assertions. |
| 4 | 4 | Worker, public API, admin transactions and anomaly reporting pass S1–S14. |
| 5 | 5 | README/API documentation matches the shipped behavior; full `mix test` passes. |

### Task 1. Write failing tests for every approved scenario
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_calendar/test/world_clock_test.exs, apps/alchemy_calendar/test/world_clock_admin_test.exs, apps/alchemy_calendar/test/world_clock_storage_test.exs, apps/alchemy_calendar/test/support/world_clock_fixtures.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13, S14

Write all scenario tests using the QA plan's named cases and assertions. Fixtures create revisions explicitly via T46 and clock rows only through the new explicit start API. Inject independent deterministic monotonic and UTC function sources; never use real sleeps. Assert the default `1/1` rate advances one game minute for one real second, while per-world rate overrides remain isolated. Exercise worker death/restart and scheduler tick reset, skipped ticks, epoch/rate isolation, zero instant conversion, unknown world, all admin operations, invalid inputs, transaction rollback, storage failure, backward UTC clamp/report and large-forward report. Verify each red test reaches its intended assertion or missing API, rather than failing in test setup. Keep these test files owned by Task 1 only.

### Task 2. Add plugin-owned clock storage and supervision declaration
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_calendar/priv/repo/migrations/20261209004800_create_world_clocks.exs, apps/alchemy_calendar/lib/alchemy_calendar/world_clock/state.ex, apps/alchemy_calendar/lib/alchemy_calendar/world_clock/supervisor.ex, apps/alchemy_calendar/lib/alchemy_calendar/manifest.ex
**Covers:** S1, S2, S5, S9, S12, S14

Create the `world_clocks` table, constraints and indexes from Storage decision. Add an Ecto schema with changeset validation and a manifest child for a calendar clock supervisor, while keeping all processes under the plugin supervisor and leaving core unchanged. The worker implementation comes in Task 4; until then the manifest child may be a named module that does not compile, so use compile/test gates after Task 4 or introduce a minimal supervisor skeleton here in `world_clock/supervisor.ex` (owned by this task) to keep intermediate compilation possible. Migration must be reversible and plugin-owned. Ensure no world row appears through reads or plugin startup.

### Task 3. Implement pure clock arithmetic and view conversion
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 2
**Files:** apps/alchemy_calendar/lib/alchemy_calendar/world_clock/calculation.ex, apps/alchemy_calendar/lib/alchemy_calendar/world_clock/view.ex
**Covers:** S2, S3, S4, S8, S10, S11, S12, S13

Implement integer/rational elapsed-time calculation, floor behavior, nonnegative and overflow guards, UTC clamp/classification, and conversion from instant plus `epoch_year` through T46's `Conversion.convert/2`. Keep it pure so injected fake clocks fully determine results. Build the coherent `View` from one state and revision snapshot. The function takes elapsed intervals as arguments and does not call `System` or `DateTime.utc_now/0` itself.

### Task 4. Implement per-world workers, API and transactional admin changes
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 3
**Files:** apps/alchemy_calendar/lib/alchemy_calendar/world_clock.ex, apps/alchemy_calendar/lib/alchemy_calendar/world_clock/worker.ex, apps/alchemy_calendar/lib/alchemy_calendar/world_clock/supervisor.ex, apps/alchemy_calendar/lib/alchemy_calendar/world_clock/storage.ex, apps/alchemy_calendar/lib/alchemy_calendar.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13, S14

Implement the public signatures above. Start only explicitly configured worlds; restore existing state under the supervisor; serialize commands through each worker. Make startup reanchor and every admin transition a transaction with locked row, revision validation/mark-used and anchor write; publish the new monotonic baseline only after commit. Persist state and anchor atomically even when the transaction fails late. Distinguish unknown-world, invalid-input and storage errors. Use the pure calculation module for running versus offline elapsed and emit Logger/telemetry anomalies. Tick callbacks may ask the worker to check transitions but must not add ticks to the clock. Update `AlchemyCalendar` only for the narrow transaction-aware revision marking helper if required; preserve T46's public contract. Confirm S1–S14 and `mix test`.

### Task 5. Document the clock API and operating configuration
**Role:** tech-writer
**Tier:** pool
**Wave:** 5
**Depends on:** 4
**Files:** apps/alchemy_calendar/README.md
**Covers:** S1, S2, S4, S6, S9, S10, S11, S12

Document explicit world creation, all API signatures and return/error shapes, per-world rate and epoch, restart/offline policy, the large-forward threshold and anomaly events, revision rebase/locking, storage failures, and the existing plugin enable and migrate-before-start workflow. State that no seed data or accounts are required. Verify examples against implementation. Run the full umbrella `mix test` once after documentation and ensure the QA plan's 14 scenarios pass.
