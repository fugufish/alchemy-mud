# Plan: Phase events and recovery
**Status:** Draft
**Task:** T50 Phase events and recovery (#50)
**PRD:** none — source of truth is issue #50@8042787; approved `qa-plan.md`@d829573
**User-visible:** no — calendar plugin events, telemetry and logs only; S1–S14 are automated ExUnit checks

## Global constraints

**Sources and scope.** Issue #50 defines AC1–AC5. GitHub was rate-limited while this plan was written, so the controller relayed the issue text, and that text matches the QA plan's acceptance-criteria references. The approved QA plan defines S1–S14, and every one is automated. There is no PRD, architecture, or UX document. Do not extend the issue. Task 1 alone writes the failing tests for every scenario. Later tasks must not weaken those assertions. If a Task 1 assertion contradicts this plan, stop and report it rather than editing the test.

**Not user-facing.** There is no UI. No seed data, throwaway accounts, feature flags, external services, or setup command are needed. Tests start the clock supervisor themselves, check out the SQL sandbox in shared mode, and use the injected monotonic and UTC fakes in `WorldClockFixtures`. Tests use no real sleeps and no live tick cadence. Call `assert_receive` or `refute_received` only after an explicit barrier (see Task 1). Keep `checkpoint_interval_ms: :infinity` in tests.

**Delivery semantics: best effort, by decision.** `AlchemyCore.EventBus.emit/1` only casts. `{:ok, event}` means the bus accepted the event for best-effort in-memory delivery, not that any handler received it. An accepted event can still be lost if its route worker dies before handling it. The issue says the bus is not an event store, so T50 adds no persistent queue, no acknowledgement, and no replay. The guarantees are:

- (a) Every phase event and sync is emitted only after the state it reports is committed.
- (b) A failure the emitter reports (`{:error, _}`, raise, throw, exit) is reported through telemetry and the log, and recovery happens on the next check.
- (c) A restart of the calendar topic's route is detected, and every running world re-emits `:calendar_state_synced` with `reason: :resync`. This covers events that were accepted but lost.
- (d) The authoritative state is always `AlchemyCalendar.now/1`. Consumers treat any sync as "drop derived phase state and re-read `now/1`".

**Verified project facts.** Checked on this worktree at `d829573`, which is base `8042787` plus the QA docs.

- The definition already carries the phases: integer `dawn_start`, `day_start`, `dusk_start`, and `night_start` minute-of-day fields.
  - `AlchemyCalendar.changeset/2` requires each to be in `0..min(hours_per_day*minutes_per_hour - 1, int4 max)` and strictly increasing (`validate_phases/1`).
  - `Conversion`'s private `phase/2` is a `cond` that maps a minute to `:night | :dawn | :day | :dusk` with start-inclusive bounds; night wraps past midnight. It tolerates unordered values: it never raises and always returns one of the four phases.
  - The database has **no** check constraint on phase order. It enforces only `hours_per_day > 0` and `minutes_per_hour > 0`, so raw SQL can store an unordered revision; S11 relies on this.
  - `world_clocks (world_id, revision)` has a foreign key to `calendar_revisions`.
  - **No migration and no new definition field are needed.**
- `WorldClock.Worker` is `restart: :temporary` and starts lazily, either through `start_world/3` with `{:started, state, definition, baseline}` or through `WorldClock.worker/2` with `:restore`.
  - It caches `state`, `definition`, and the monotonic `baseline`, and replaces them only after `transact/2` commits.
  - `change/2` returns `{:ok, view, data}` for `:checkpoint` and for each admin operation.
  - `restore/2` reports `[:alchemy_calendar, :world_clock, :utc_jump]` and folds no offline time (T124).
- `WorldClock.Supervisor` is `:rest_for_one` over a `Registry` and a worker `DynamicSupervisor`. It keeps its resolved options in the registry meta and validates each with `validate!/4`.
  - The fixtures start it under its default name.
  - `Storage` has `get/1`, `lock_clock/1`, `lock_revision/2`, `mark_used/1`, `insert/1`, `update/1`, `transaction/1`, and `rollback/1`.
  - `WorldClockFixtures.FailingStorage` forwards undefined functions.
- `Alchemy.Event.supported_schema_versions/0` is `[1]`. An event needs `type`, `schema_version`, `source`, exactly one of `target`/`topic` (a topic is an atom), and a map `payload`.
  - `EventBus.emit/1` casts to the `{:topic, topic}` route worker. It returns `{:ok, event}`, a validation error, or `{:error, {:route_down, reason}}` when the worker cannot be started.
  - `AlchemyCore.EventBus.Route.whereis/1` (public, specced) returns the live route pid or `nil`.
  - Terminating child `AlchemyCore.EventBus.RouteSupervisor` of `AlchemyCore.EventBus` kills every route worker and makes `emit/1` return `{:route_down, _}`. `Supervisor.restart_child/2` brings it back.
  - Sync handlers run inside the route worker in `{order, id}` order.
- `:scheduled_systems` registrations name a `module` that implements `handle_event/2`, with `metadata` `%{every: pos_integer, config: term}`.
  - `SystemSubscription.plugin_handlers/1` maps each to a sync `:event_handlers` registration keyed `{:scheduled_system, key}`, filtered on `%{type: :system_tick, target: {:scheduled_system, {owner, key}}}`.
  - `SystemSubscription.event/2` builds the tick attrs.
  - The handler runs inside the tick route worker under a 5 s dispatch timeout. It must not `dispatch` and must only do quick casts.
  - The core tick interval is 100 ms.
- `apps/alchemy_calendar/test/manifest_test.exs` currently asserts `snapshot.registrations == []` and `manifest.registrations == []`. S14 makes both non-empty.

**Decisions.**

1. *Phase derivation.* A new pure module, `AlchemyCalendar.Phases`, holds the phase rules.
   - `phase_of_minute/2` is the existing tolerant `cond` moved out of `Conversion`, which delegates to it. It never validates, so `Conversion.convert/2`, `View.build`, worker start and restore, and `now/1` keep working on a stored revision with unordered bounds.
   - `boundaries/1` is the strict runtime check used **only** on the phase-detection path. It applies the same rules as `validate_phases/1` and returns `{:ok, [{:dawn, d}, {:day, y}, {:dusk, k}, {:night, n}]}` or `{:error, reason}`, where `reason` is `:invalid_day_length`, `{:boundary_out_of_range, phase}`, or `{:unordered_boundaries, earlier_phase, later_phase}`.
   - `crossings(boundaries, minutes_per_day, from, to)` counts the boundary instants `x` with `from < x <= to` in O(4) with `Integer.floor_div`; it never loops over days. It returns `nil` or `%{crossed: n, boundary: %{phase: p, instant: x_max}}`, where `x_max` is the latest crossed boundary instant. With valid boundaries, the phase at `to` equals `boundary.phase`.
   - Rejected: a new phases field or migration. The four existing fields already express dawn/day/dusk/night, and T46 already orders them.
   - Rejected: strict validation inside `Conversion`, because then a worker holding a corrupt stored revision could not start or answer `now/1`.
2. *Observed-boundary cursor.* Each worker's state map gains `cursor: %{revision, instant, phase}`, `pending_sync: nil | reason`, and `invalid_reported: nil | revision`. The cursor is in memory only.
   - It is set from the committed view on worker init and after every successful admin change or sync.
   - It advances only when the emitter accepts a `:calendar_phase_changed` event.
   - Invariant: `cursor.instant <= ` committed `instant_minutes`. Only `set_time` moves time backward, and it resets the cursor.
   - Rejected: a persisted cursor column. The bus is not an event store, and after any restart the sync tells consumers to re-derive state, so durability would add a migration and buy nothing.
3. *Tick-prompted check.* `AlchemyCalendar.WorldClock.PhaseCheck` is registered as `:scheduled_systems` key `:phase_check` with `metadata: %{every: 10}`, which is 1 s at the 100 ms tick.
   - On each `:system_tick` it does only casts: `:tick` to the clock `Coordinator` (Decision 4), then `:check` to every registered worker. It returns `:ok`.
   - A check reads `Calculation.current_instant(state, elapsed)`. It writes nothing unless a boundary was crossed or a sync is pending.
   - Ticks never advance time; time comes only from the monotonic fold (S13).
   - Rejected: `GenServer.call` per worker, or a restore, inside the handler. Either could exceed the 5 s dispatch timeout, and the scheduler would then tear down the tick route.
   - Rejected: driving time by tick count, which the issue forbids.
4. *Coordinator: startup restore sweep and route watch.* A new `AlchemyCalendar.WorldClock.Coordinator` GenServer and a `Task.Supervisor` are added as children of `WorldClock.Supervisor`, after the worker `DynamicSupervisor` (order: Registry, workers, tasks, coordinator, still `:rest_for_one`). Their names come from the supervisor name: `coordinator/1` and `task_supervisor/1`.
   - **Restore sweep (controller decision, option A, with retry).**
     - Coordinator state: `sweep: :pending | {:running, ref} | :done`, plus `waiters`. It starts as `:pending`.
     - `:tick` in `:pending` starts one `Task.Supervisor.async_nolink` task. `:tick` while running or done is ignored, so sweeps never overlap.
     - The task calls `config.storage.list_world_ids/0` (new; `SELECT world_id FROM world_clocks ORDER BY world_id`). For each world ID not in the registry, it calls `WorldClock.ensure_restored/1` (new, `@doc false`, which wraps the private `start_worker(config, id, :restore)`).
     - It reports `:restore_failed` per world that fails and returns `{:ok, failed_ids}`.
     - The coordinator becomes `:done` only when `failed_ids == []`. Otherwise it returns to `:pending`, so the failed worlds are retried on the next tick; restored worlds are skipped because they are registered. A failed list read, or a crashed task (`:DOWN`), reports `:restore_failed` with `world_id: nil` and returns to `:pending`.
     - `await_sweep/1` (`@doc false`, for tests) replies at once when no sweep is running. Otherwise it defers the reply until the sweep ends.
     - A coordinator or supervisor restart starts again at `:pending`, so a plugin restart sweeps again.
     - Each worker start (`:started` or `:restore`) emits `:calendar_state_synced`. Lazy start on first `now/1` or admin call is kept.
   - **Route watch (closes the accepted-but-lost gap).**
     - After every accepted emit, a worker casts `{:watch_route, Route.whereis({:topic, :calendar})}` to the coordinator, unless the pid is `nil`.
     - The coordinator keeps `route: nil | {pid, monitor_ref}`.
     - Watching the pid it already monitors does nothing. Watching a pid while `route` is `nil` monitors it.
     - Watching a *different* pid while it monitors another, or a `:DOWN` for the monitored pid, counts as a route restart. The coordinator sets `route` to the new pid (monitoring it) or to `nil`, emits `:calendar_route_restarted` telemetry, and casts `:resync` to every registered worker.
     - A pid that is already dead when monitored yields an immediate `:DOWN`, so a route that dies between the emit and the watch is still caught.
     - Each world sends one resync per route incarnation. The resync emits themselves start the new route, which the coordinator then monitors with no further resync.
   - Rejected: bulk restore inside the tick handler (the timeout problem in Decision 3).
   - Rejected: starting every worker in `Supervisor.init/1`. That does database I/O at plugin boot, before migrations are guaranteed, and the manifest doc says boot reads nothing.
   - Rejected: a bus-level ack or redelivery, which would change core, and which the issue rules out.
5. *Event envelopes (one topic, version 1).* Both events use `topic: :calendar`, `schema_version: 1` (the only envelope version core accepts), and `source: {:world_clock, world_id}`. The payload is the v1 contract for each type. Fields may be added but never renamed or removed; a breaking change needs a new `type`.
   - `:calendar_phase_changed` payload: `%{world_id, revision, instant, previous_phase, phase, boundary: %{phase, instant}, crossed}` with `crossed >= 1`. `previous_phase` is `cursor.phase`. `phase` may equal `previous_phase` after a whole-cycle skip; the event is still emitted because a boundary was crossed.
   - `:calendar_state_synced` payload: `%{world_id, revision, instant, phase, paused, rate: {n, d}, reason}`, where `reason` is `:started | :restored | :set_time | :set_rate | :pause | :resume | :rebase | :resync`. `instant`, `revision`, and `phase` come from the committed `View` (`view.instant`, `view.revision`, `view.moment.phase`).
   - An admin change emits only a sync, even if its fold crossed a boundary. The cursor resets to the committed state.
   - Rejected: separate topics per type, because the issue asks for a single calendar topic.
   - Rejected: a payload `version` key, which would duplicate `schema_version`.
6. *Emission after the durable write.* A phase event or a `:resync` sync is emitted only after a successful `transact/2` that commits the instant it reports.
   - A check that finds a crossing, or a pending sync, first runs the existing `:checkpoint` change. It then evaluates against the committed `instant_minutes`.
   - The explicit `checkpoint/1` and the periodic `:checkpoint` timer also run phase detection after their commit.
   - Emission happens in the worker, outside any transaction, through `config.emit`. A new supervisor option `:emit` (arity 1, default `&AlchemyCore.EventBus.emit/1`) is the test seam.
7. *Failure handling (no persistent queue).* `Events.emit/2` wraps `config.emit`. It turns `{:error, r}`, any other return, a raise, a throw, or an exit into `{:error, reason}`, so a send failure never crashes the worker.
   - On a failed phase emission, the cursor stays where it was.
   - On a failed sync emission, `pending_sync` is set.
   - A `:resync` cast from the coordinator sets `pending_sync: :resync` and runs the pending path at once.
   - The pending path comes first in every check: commit a checkpoint, emit a sync with `reason: :resync` built from the committed view, and on acceptance clear `pending_sync` and reset the cursor.
   - Otherwise the check computes crossings from the unchanged cursor and publishes the *current* state once, with the cumulative count. Nothing is buffered or replayed.
   - An emission failure never rolls back or rewrites the committed row.
8. *Telemetry and logs.* Every event name is prefixed `[:alchemy_calendar, :world_clock, …]`. Each logs at `:warning` with `world_id` metadata, except where noted.
   - `:utc_jump`: unchanged (T48/T124). This is the "clock jump" signal.
   - `:phase_boundaries_skipped`: fires when `crossed >= 2`. Measurements `%{crossed: n}`. Metadata `%{world_id, revision, previous_phase, phase, from_instant, instant}`.
   - `:invalid_definition`: measurements `%{count: 1}`, metadata `%{world_id, revision, reason}`. It fires once per revision per worker incarnation. While a definition is invalid, the check does not write or emit.
   - `:emit_failed`: measurements `%{count: 1}`, metadata `%{world_id, type, reason}`.
   - `:check_failed`: measurements `%{count: 1}`, metadata `%{world_id, reason}`. The commit before an emission failed; the cursor is unchanged and nothing is emitted.
   - `:restore_failed`: measurements `%{count: 1}`, metadata `%{world_id, reason}`. One per failed world. `world_id` is `nil` when the list read failed or the sweep crashed.
   - `:calendar_route_restarted`: measurements `%{worlds: n}` (workers told to resync), metadata `%{old_pid, new_pid}`. It logs at `:info`, because a route restart is recoverable by design.

**Out of scope.** Persisting the cursor; bus acknowledgements or redelivery; migrations; changes to admin API signatures or return values; changes to core (`AlchemyCore.*`, `Alchemy.Event`); weather or other consumers; season and holiday events; changes to `world_clock_race_test.exs`; changes to the existing T48/T124 assertions, except the two manifest `registrations` assertions that S14 replaces.

## Waves

| Wave | Tasks | Gate |
| --- | --- | --- |
| 1 | 1 | The S1–S14 tests compile and fail on current code for the reasons in Task 1. The other calendar tests still pass; the edited manifest test is expected to fail. `mix compile` passes. |
| 2 | 2, 3 | `Phases`, `Events`, the `:emit` option, and `Storage.list_world_ids/0` exist, and their own unit tests pass. The existing calendar tests pass. S1–S14 may still fail. |
| 3 | 4 | All of `apps/alchemy_calendar/test` passes, including S1–S14. `mix compile --warnings-as-errors` passes. |
| 4 | 5 | The README describes the shipped contract. `mix test` (full umbrella) passes. |

### Task 1. Write failing tests for every automated scenario
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_calendar/test/world_clock_phase_event_test.exs, apps/alchemy_calendar/test/world_clock_sync_event_test.exs, apps/alchemy_calendar/test/world_clock_event_recovery_test.exs, apps/alchemy_calendar/test/manifest_test.exs, apps/alchemy_calendar/test/support/world_clock_fixtures.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13, S14

Use the QA plan's test names exactly.

- Every new module is `async: false`, calls `checkout_shared!/0`, uses `fake_clock/0` and `start_clocks!/2`, and passes explicit `rate: {1, 1}` (1000 ms = 1 game minute) unless stated otherwise.
- The fixture calendar (`CalendarFixtures.valid_attrs/0`) has a 40-minute day with boundaries dawn 5, day 10, dusk 25, night 30, so instant 0 is `:night`.
- Resolve unbuilt modules at runtime, as the fixtures already do, so the tests compile before the implementation exists.

**Fixture additions** to `world_clock_fixtures.ex`. Keep every existing helper unchanged.

- `WorldClockFixtures.CalendarSink`: an `Alchemy.EventHandler` whose `handle_event/2` sends `{:calendar_event, event}` to the pid in its config, only for types `:calendar_phase_changed` and `:calendar_state_synced`, and returns `:ok`.
- `subscribe_calendar!/0`: `EventBus.subscribe(%{id: {:calendar_test, make_ref()}, filter: %{topic: :calendar}, mode: :sync, handler: CalendarSink, config: self()})`, with `on_exit` unsubscribe.
- `WorldClockFixtures.GateSink`: a sync handler with `order: -1`, subscribed by `subscribe_gate!/0` with filter `%{topic: :calendar, type: :calendar_phase_changed}`. On its first event it sends `{:gated, event}` to the test and blocks in `receive do :release -> :ok end`.
- `flush_calendar!/0` is the barrier. It asserts `{:ok, _, _} = EventBus.dispatch(%{type: :calendar_test_barrier, schema_version: 1, source: :test, topic: :calendar})`.
- `coordinator/0`: `AlchemyCalendar.WorldClock.Supervisor.coordinator()`, resolved at runtime.
- `sync_coordinator!/0`: `:sys.get_state(coordinator())`, which forces the coordinator to drain already-delivered messages such as `:DOWN` and `:watch_route`.
- `tick!(world_ids, opts \\ [])`, in order:
  1. Builds the tick event with `Alchemy.Event.new(SystemSubscription.event({:calendar, :phase_check}, 1))`.
  2. Calls `AlchemyCalendar.WorldClock.PhaseCheck.handle_event(event, nil)` and asserts `:ok`.
  3. Calls `AlchemyCalendar.WorldClock.Coordinator.await_sweep(coordinator())`.
  4. Calls `sync_coordinator!/0`.
  5. Calls `now!/1` for each world, so each worker has processed its `:check` and any `:resync` casts.
  6. Calls `flush_calendar!/0`, unless given `flush: false`.
- `calendar_events/0` returns the `{:calendar_event, e}` messages already in the mailbox, collected with `receive … after 0`. `drain_calendar!/0` discards them.
- `attach_clock_telemetry(names)` forwards each `[:alchemy_calendar, :world_clock, name]` as `{:clock_telemetry, name, measurements, metadata}`, with `on_exit` detach.
- `WorldClockFixtures.FailingEmitter`:
  - `mode!/1` stores `:ok | :error | :raise | :exit` in `:persistent_term`, erased `on_exit`.
  - `emit/1` forwards to `EventBus.emit/1` in `:ok` mode. Otherwise it returns `{:error, :injected_emit_failure}`, raises, or exits.
  - Use it via `start_clocks!(clock, emit: &WorldClockFixtures.FailingEmitter.emit/1)`.
- `WorldClockFixtures.SelectiveStorage`: like `FailingStorage`, but raises `DBConnection.ConnectionError` only for `lock_clock/1` of a world ID in the set stored by `fail_worlds!/1` (`:persistent_term`, erased `on_exit`). Every other call forwards.
- `stop_route_supervisor!/0` and `restart_route_supervisor!/0`: `Supervisor.terminate_child` and `Supervisor.restart_child(AlchemyCore.EventBus, AlchemyCore.EventBus.RouteSupervisor)`, plus an `on_exit` that restarts it if it is still stopped.
- `worker_pid/1`: `Registry.lookup(Supervisor.registry(), world_id)`.
- `kill_worker!/1`: monitors the worker, calls `Process.exit(pid, :kill)`, and asserts `assert_receive {:DOWN, …}`.

In every test, call `subscribe_calendar!/0` before the action under test. Call `drain_calendar!/0` after the `:started` sync unless that sync is being asserted. When running with `FailingEmitter`, start the world in mode `:ok` and drain before switching modes; a failed `:started` sync would set `pending_sync`.

**`world_clock_phase_event_test.exs`.**
- **S1** "emits one calendar_phase_changed event when a tick-prompted check crosses a boundary":
  - Start `w-phase`, advance 5_000, and `tick!(["w-phase"])`.
  - Expect exactly one event with `type: :calendar_phase_changed`, `schema_version: 1`, `topic: :calendar`, and payload `%{world_id: "w-phase", revision: 1, instant: 5, previous_phase: :night, phase: :dawn, boundary: %{phase: :dawn, instant: 5}, crossed: 1}`.
  - A second `tick!` with no elapsed time emits nothing.
- **S2** "emits nothing when a tick-prompted check finds no boundary crossed": advance 4_000 and `tick!`. No phase event arrives, and the row's `instant_minutes` is still 0 (a check without a crossing writes nothing).
- **S3** "emits the resulting phase once with a crossed count after skipping intermediate boundaries, and reports skipped-boundary telemetry with that count":
  - Attach `[:phase_boundaries_skipped]`.
  - Advance 7_000 and `tick!`. Expect dawn with `crossed: 1` and no skip telemetry; drain.
  - Advance 20_000 (instant 27) and `tick!`. Expect exactly one event: `previous_phase: :dawn`, `phase: :dusk`, `crossed: 2`, `boundary: %{phase: :dusk, instant: 25}`, and no `:day` event. Expect telemetry `%{crossed: 2}` with matching `world_id`, `revision`, `from_instant: 7`, `instant: 27`.
  - Advance 80_000 (instant 107) and `tick!`. Expect one event, `previous_phase: :dusk`, `phase: :dusk`, `crossed: 8`, `boundary: %{phase: :dusk, instant: 105}`, and telemetry `crossed: 8`.
- **S4** "keeps per-world boundary cursors and events independent across two differently configured worlds":
  - Start `w-a` on fixture revision 1 at `{1, 1}`. Create two revisions for `w-b`, the second with `hours_per_day: 6, minutes_per_hour: 10, dawn_start: 12, day_start: 20, dusk_start: 40, night_start: 50`, and start `w-b` on revision 2 at `rate: {2, 1}`.
  - Advance 6_000 and `tick!(["w-a", "w-b"])`. Expect two events, each `crossed: 1`: `w-a` at revision 1, instant 6, dawn@5; `w-b` at revision 2, instant 12, dawn@12.
  - Advance 4_000 and tick. `w-a` reaches day@10 at instant 10; `w-b` reaches day@20 at instant 20.
  - Run `set_time("w-a", 0)` and drain its sync. Advance 1_000 and tick: no event (`w-a` is at 1, `w-b` at 22).
  - Advance 9_000 and tick. `w-a` emits `previous_phase: :night`, `phase: :day`, `crossed: 2`, `boundary: %{phase: :day, instant: 10}`, because its cursor was reset. `w-b` emits `previous_phase: :day`, `phase: :dusk`, `crossed: 1`, dusk@40, because its cursor was untouched.
- **S11** "reports telemetry for an invalid definition at check time and emits no phase event":
  - Start `w-bad`. Run raw SQL `UPDATE calendar_revisions SET day_start = 3 WHERE world_id = 'w-bad' AND revision = 1`, then `kill_worker!` and `now!`. The restore must **succeed** with the unordered stored bounds (tolerant `Conversion`).
  - Attach `[:invalid_definition]`, drain, and record `clock_row/1`.
  - Advance 6_000 and `tick!` under `capture_log`. Expect telemetry metadata `world_id: "w-bad"`, `revision: 1`, and a non-nil `reason`, plus a log line naming the world.
  - Expect no phase event, and a `clock_row/1` equal to the recorded row on `instant_minutes`, remainder, and `anchor_utc`.
  - A second `tick!` produces no second `:invalid_definition`.
- **S13** "leaves the stored instant unchanged when a tick only prompts a check":
  - (a) Advance 6_000 and `checkpoint!`, which emits the dawn event; drain it. Record the row and `tick!` with no elapsed time. The row and `now!.instant` are still 6, and no event arrives.
  - (b) Run with `FailingEmitter`. In mode `:error`, advance 6_000 and `checkpoint!`: the row is 6. In mode `:ok`, `tick!` with no elapsed time. Exactly one `:calendar_phase_changed` arrives (`instant: 6`, `crossed: 1`), and the row and `now!` are still 6.

**`world_clock_sync_event_test.exs`.**
- **S5** "emits calendar_state_synced on worker startup consistent with now/1":
  - (a) `start_world("w-sync", 1, rate: {1, 1})` emits one sync: `reason: :started`, `instant: 0`, `revision: 1`, `phase: :night`, `paused: false`, `rate: {1, 1}`. It equals `now!/1` on instant, revision, and `moment.phase`.
  - (b) Plugin-start path: start `w-s1` and `w-s2` at different rates, advance, and `checkpoint!` both. Then `restart_clocks!(clock)` and `subscribe_calendar!`. `tick!([])`, with no earlier `now!`, yields exactly one `reason: :restored` sync per world. Each `now!/1` then matches its event, and a second `tick!` emits no sync.
- Additional test in the same file (covers S5), "retries startup restore for worlds that failed until every persisted clock is restored":
  - Start `w-r1`, `w-r2`, `w-r3`, then `restart_clocks!(clock, storage: WorldClockFixtures.SelectiveStorage)` with `fail_worlds!(["w-r2"])`. Attach `[:restore_failed]` and subscribe.
  - `tick!([])`: syncs `:restored` for `w-r1` and `w-r3` only, plus `:restore_failed` with `world_id: "w-r2"`.
  - `fail_worlds!([])`, then `tick!([])`: exactly one `:restored` sync, for `w-r2`.
  - A third `tick!([])`: no sync and no telemetry, because the sweep is done.
  - In the same test, a tick handler call returns `:ok` without waiting for the sweep: the handler returns before `await_sweep/1` is called.
- **S6** "emits calendar_state_synced on worker restart matching the restored now/1 view": advance 3_000, `checkpoint!`, and drain. `kill_worker!`, then `now!` and `flush_calendar!`. Expect one sync, `reason: :restored`, `instant: 3`, equal to `now!/1`.
- **S7** "emits calendar_state_synced after a successful admin change, consistent with now/1":
  - Run `set_time(17)`, `set_rate({2, 1})`, `pause`, `resume`, and `rebase(2)` (create revision 2 first).
  - After each, `flush_calendar!` and expect exactly one sync whose `reason` is the operation name and whose instant, revision, phase, paused, and rate equal the returned view and a following `now!/1`.
  - No `:calendar_phase_changed` arrives.
- **S8** "emits no calendar_state_synced after a rejected admin change":
  - Run the clocks with `before_commit: before_commit_hook()`.
  - These calls each return an error: `set_time(-1)`, a second `pause`, `rebase(99)`, `now("missing")`, and `set_time(9)` under `arm_rollback!(true)`.
  - After `flush_calendar!`, no sync arrived for any of them, and `now!/1` equals the view from before the call.

**`world_clock_event_recovery_test.exs`.**
- **S9** "reports a failed emission via telemetry and recovers on the next check by re-deriving and emitting current state, without losing or resetting durable time". Attach `[:emit_failed, :calendar_route_restarted]`, start `w-r` and `w-q`, subscribe, and drain.
  - (a) Bus down at a crossing:
    1. Advance 6_000 and `stop_route_supervisor!`. The coordinator sees its monitored route `:DOWN` and casts `:resync`.
    2. Run `tick!(["w-r", "w-q"], flush: false)` under `capture_log`. Expect `:calendar_route_restarted`, then `:emit_failed` for `w-r` with `type: :calendar_state_synced` and `reason` matching `{:route_down, _}`.
    3. The `w-r` row is the committed instant 6: the commit happened and was not rolled back or reset.
    4. `restart_route_supervisor!` and `tick!` with no elapsed time. Exactly one sync per world arrives with `reason: :resync`. `w-r` reports `instant: 6`, `phase: :dawn`, matching `now!/1`.
    5. No `:calendar_phase_changed` arrives for the missed dawn crossing (the current state was re-derived; nothing buffered was replayed). The row is still 6.
  - (b) Admin change during an outage: `stop_route_supervisor!`. `set_time("w-r", 20)` returns `{:ok, _}`, and `:emit_failed` reports `type: :calendar_state_synced`. `restart_route_supervisor!`, advance 2_000, and `tick!`. Exactly one `w-r` sync arrives with `reason: :resync` and `instant: 22`, not a `:set_time` copy. The row is 22.
  - (c) Accepted but lost:
    1. `subscribe_gate!`, advance until `w-r` crosses its next boundary, and `tick!(["w-r", "w-q"], flush: false)`.
    2. `assert_receive {:gated, %{type: :calendar_phase_changed}}`. The emit was accepted and the worker's cursor advanced, but the route is blocked before `CalendarSink`.
    3. `stop_route_supervisor!`, `restart_route_supervisor!`, `sync_coordinator!`, then `tick!` with no elapsed time.
    4. Expect `:calendar_route_restarted`, and exactly one `reason: :resync` sync each for `w-r` and `w-q`, with instants equal to `now!/1`. The gated phase event never reached `CalendarSink`.
- **S10** "keeps the worker alive and its cursor correct after a stubbed emission failure": run with `FailingEmitter`, start in mode `:ok`, and drain.
  - Mode `:raise`: advance 6_000 and `tick!`. The worker pid is unchanged and `:emit_failed` fires.
  - Mode `:exit`: same result.
  - Mode `:error`: advance 20_000 (instant 26), `tick!`, and `:emit_failed` fires again.
  - Mode `:ok`: `tick!` with no elapsed time. Exactly one event arrives: `previous_phase: :night`, `phase: :dusk`, `instant: 26`, `crossed: 3`, `boundary: %{phase: :dusk, instant: 25}`. The pid is still the original.
- **S12** "pairs a UTC-jump anomaly report with a consistent state-synced event and correct phase handling":
  1. Attach `utc_jump`. Advance 3_000, `checkpoint!`, and `stop_clocks!`.
  2. `advance_utc(clock, -60_000)`, `start_clocks!`, `subscribe_calendar!`, and `now!` under `capture_log`. Expect `utc_jump` with `direction: :backward`, and one sync with `reason: :restored`, `instant: 3`, `phase: :night`. `tick!` emits no phase event.
  3. `stop_clocks!`, `advance_utc(clock, (2 * 86_400 + 30) * 1000)`, `start_clocks!`, `subscribe_calendar!`, and `now!`. Expect `:forward`, and a sync at instant 3 with no phase event.
  4. Advance 2_000 and `tick!`. Exactly one dawn@5 event arrives with `crossed: 1`.

**`manifest_test.exs`.**
- In the existing test, replace only the two `registrations == []` assertions. `snapshot.registrations` and `manifest.registrations` each equal one `%Alchemy.Plugin.Registration{type: :scheduled_systems, key: :phase_check, owner: :calendar, module: AlchemyCalendar.WorldClock.PhaseCheck, contract_version: Alchemy.Plugin.contract_version(), metadata: %{every: 10}}`, with the module resolved at runtime.
- **S14** "registers the phase-check scheduled system with the tick scheduler and reaches it on a dispatched tick":
  1. `SystemSubscription.plugin_handlers(snapshot.registrations)` returns one `:event_handlers` registration with key `{:scheduled_system, :phase_check}`, `metadata.mode == :sync`, and `metadata.filter == %{type: :system_tick, target: {:scheduled_system, {:calendar, :phase_check}}}`.
  2. `SystemSubscription.plugin_bus_id(:calendar, :phase_check) == {:plugin, :calendar, {:scheduled_system, :phase_check}}`.
  3. Subscribe a runtime subscription with that filter, handler, and config under a test ID, with `on_exit` unsubscribe. Do not call `install_plugin_handlers/1`.
  4. Check out the sandbox, start the clocks, start a world at `{1, 1}`, subscribe, drain, and advance 6_000.
  5. `EventBus.dispatch(SystemSubscription.event({:calendar, :phase_check}, 1))` returns `{:ok, _, [{_id, :ok}]}`.
  6. `now!` and `flush_calendar!`. Exactly one dawn `:calendar_phase_changed` arrives.

Run the five files. Every new test fails on current code with an assertion failure or an `UndefinedFunctionError`, never with a compile error. The other calendar tests stay green; the edited manifest test fails on `registrations`. `mix compile` passes.

### Task 2. Add the pure phase module
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_calendar/lib/alchemy_calendar/phases.ex, apps/alchemy_calendar/lib/alchemy_calendar/conversion.ex, apps/alchemy_calendar/test/phases_test.exs
**Covers:** S3, S4, S11

Write `phases_test.exs` first. Then implement `AlchemyCalendar.Phases` as Decision 1 describes: `phase_of_minute/2` (tolerant), `boundaries/1` (strict), `minutes_per_day/1`, and `crossings/4`.

`crossings/4` requires `to >= from`. For each boundary `{p, b}`, its count is `floor_div(to - b, m) - floor_div(from - b, m)` and its latest instant is `floor_div(to - b, m) * m + b`. Sum the counts, and pick the greatest latest instant among boundaries with a positive count.

Unit tests:
- On the fixture day: 0→5 is dawn/1, 0→4 is `nil`, 7→27 is dusk@25/2, 27→107 is dusk@105/8, 5→5 is `nil`.
- A day with `dawn_start == 0`.
- A jump of `10**15` minutes.
- Each `boundaries/1` reason.
- `phase_of_minute/2` agrees with `Conversion.convert/2` for every minute of the fixture day.
- `phase_of_minute/2` and `Conversion.convert/2` still return one of the four phases, without raising, for a definition with unordered bounds (dawn 5, day 3).

Replace `Conversion`'s private `phase/2` with a call to `Phases.phase_of_minute/2`, with identical results. `conversion_test.exs` stays green. Do not touch the world-clock files.

### Task 3. Add event builders, safe emission, reporters, the `:emit` option and world listing
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_calendar/lib/alchemy_calendar/world_clock/events.ex, apps/alchemy_calendar/lib/alchemy_calendar/world_clock/supervisor.ex, apps/alchemy_calendar/lib/alchemy_calendar/world_clock/storage.ex, apps/alchemy_calendar/test/world_clock_events_test.exs
**Covers:** S5, S9, S10, S12

Create `AlchemyCalendar.WorldClock.Events`, a functions-only module:
- `topic/0` returns `:calendar`.
- `phase_changed(world_id, revision, instant, previous_phase, crossing)` and `state_synced(world_id, view, reason)` build the attrs from Decision 5.
- `emit(config, attrs)` calls `config.emit`. It returns `:ok` on `{:ok, _}`. On any other result, raise, throw, or exit, it returns `{:error, reason}` and calls `report_emit_failed/3`.
- `report_skipped(metadata, crossed)`, `report_invalid_definition/3`, `report_emit_failed/3`, `report_check_failed/2`, `report_restore_failed/2`, and `report_route_restarted(old_pid, new_pid, worlds)` each run `:telemetry.execute` with the names, measurements, and metadata in Decision 8, and write one log line at the level given there.

In `WorldClock.Supervisor`, add the `:emit` option: default `&AlchemyCore.EventBus.emit/1`, validated with `is_function(&1, 1)`, and documented. Add the name helpers `task_supervisor/1` and `coordinator/1`, derived from the supervisor name like `registry/1`. Do not add the children yet; Task 4 does that.

Add `Storage.list_world_ids/0` (`SELECT world_id … ORDER BY world_id`) with `@doc` and `@spec`.

`world_clock_events_test.exs` checks:
- the builders pass `Alchemy.Event.new/1` and carry exactly the payload keys;
- each failure shape becomes `{:error, _}` and one `:emit_failed`;
- each reporter emits its exact name;
- `list_world_ids/0` is sorted.

Do not edit `worker.ex`.

### Task 4. Wire detection, sync, coordinator and the scheduled system
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 2, 3
**Files:** apps/alchemy_calendar/lib/alchemy_calendar/world_clock/worker.ex, apps/alchemy_calendar/lib/alchemy_calendar/world_clock/coordinator.ex, apps/alchemy_calendar/lib/alchemy_calendar/world_clock/phase_check.ex, apps/alchemy_calendar/lib/alchemy_calendar/world_clock/supervisor.ex, apps/alchemy_calendar/lib/alchemy_calendar/world_clock.ex, apps/alchemy_calendar/lib/alchemy_calendar/manifest.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13, S14

**Worker** (Decisions 2, 6, and 7):
- `ready/5` takes the committed view and a sync reason, sets `cursor` from the view, and emits a sync with reason `:started` or `:restored` after init's commit. On restore, `report_utc_jump/2` runs first. A failed sync sets `pending_sync`.
- After a successful admin `{:change, op}`, emit a sync with `reason` = the operation name (`:rebase` for `{:rebase, _}`), and reset `cursor` and `invalid_reported`. A failed change emits nothing and leaves the state unchanged.
- After a successful `:checkpoint` (call or timer), run `observe/1`:
  - If `pending_sync` is set, emit a `:resync` sync from the committed view and reset the cursor.
  - Otherwise, if `Phases.boundaries/1` fails, report it once per revision.
  - Otherwise, compute `crossings(cursor.instant, state.instant_minutes)`. When there are any, report skipped boundaries if `crossed >= 2`, emit, and advance the cursor only on `:ok`.
- `handle_cast(:check)`:
  - A pending sync goes through `change(data, :checkpoint)` and then `observe`.
  - An invalid definition is reported once, with no write.
  - When `crossings(cursor.instant, Calculation.current_instant(state, elapsed))` is `nil`, do nothing.
  - Otherwise run `change(data, :checkpoint)` and then `observe`. If the change fails, run `report_check_failed`, leave the cursor alone, and emit nothing.
- `handle_cast(:resync)`: set `pending_sync: :resync`, then run the pending path.
- After every `:ok` emit, cast `{:watch_route, pid}` to the coordinator when `AlchemyCore.EventBus.Route.whereis({:topic, Events.topic()})` returns a pid. Skip the cast when the coordinator is not running.
- Never emit inside `transact/2`.
- Update the `@moduledoc` to cover events, the cursor, and best-effort delivery.

**Coordinator** (Decision 4): a GenServer with state `%{config, sweep, waiters, route}`.
- `handle_cast(:tick)` starts at most one sweep with `Task.Supervisor.async_nolink(task_supervisor, …)`.
- The task lists the IDs, calls `WorldClock.ensure_restored/1` for each unregistered ID, reports `:restore_failed` per failure, and returns `{:ok, failed_ids}`. A list-read error is reported with `world_id: nil` and returned as `:error`.
- On the task result, the coordinator moves to `:done` only when `failed_ids == []`; otherwise it returns to `:pending`. A task `:DOWN` reports and returns to `:pending`. The task ref is demonitored with flush.
- `await_sweep/1` (`@doc false`) defers its reply until the running sweep ends.
- `handle_cast({:watch_route, pid})` and the route `:DOWN` follow Decision 4. On a restart, report `:calendar_route_restarted` and cast `:resync` to every registered worker.

**Supervisor:** append `{Task.Supervisor, name: task_supervisor(name)}` and `{Coordinator, config}`, named `coordinator(name)`, after the worker `DynamicSupervisor`. The strategy stays `:rest_for_one`. Update the moduledoc.

**`PhaseCheck`:** `@behaviour Alchemy.EventHandler`.
- `handle_event(%Alchemy.Event{type: :system_tick}, config)` resolves the supervisor name from `config[:supervisor]`, defaulting to `AlchemyCalendar.WorldClock.Supervisor`. It returns `:ok` without work when the supervisor is not running (`ArgumentError` from `config/1`, or no coordinator process).
- Otherwise it runs `GenServer.cast(coordinator, :tick)` and `GenServer.cast(pid, :check)` for every pid from `Registry.select(registry, [{{:_, :"$1", :_}, [], [:"$1"]}])`, then returns `:ok`.
- It never calls, restores, or touches storage. Any other event returns `:ok`.

**`WorldClock`:** add `ensure_restored/1` (`@doc false`). It resolves the config, returns `{:ok, pid}` for an already-registered world, and otherwise calls `start_worker(config, id, :restore)`. It returns `{:ok, pid}` or `{:error, reason}`. Update the `@moduledoc` to cover the startup restore, events, and best-effort delivery.

**Manifest:** add `registrations: [%Alchemy.Plugin.Registration{type: :scheduled_systems, key: :phase_check, owner: :calendar, module: AlchemyCalendar.WorldClock.PhaseCheck, contract_version: Alchemy.Plugin.contract_version(), metadata: %{every: 10}}]`, and update the moduledoc: boot still reads nothing, and the first tick restores.

Do not edit tests. Run all of `apps/alchemy_calendar/test`, including `world_clock_race_test.exs` and the T48/T124 files. All pass, and `mix compile --warnings-as-errors` is clean.

### Task 5. Document the event contract
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 4
**Files:** apps/alchemy_calendar/README.md
**Covers:** S1, S5, S9, S14

Add a "Phase and sync events" section to the README covering:
- the `:calendar` topic, `schema_version: 1`, and both payloads with every field and every `reason`;
- best-effort delivery, and that a sync means "re-read `AlchemyCalendar.now/1`";
- ticks only prompt checks (about 1 s, `every: 10`);
- the first-tick restore sweep and its retry;
- route-restart resync;
- admin changes emit only a sync;
- there is no queue or replay;
- the seven telemetry event names with their measurements and metadata.

Update the README's "workers start lazily" sentence. Change no code. Run the full umbrella `mix test` once and report the result.
