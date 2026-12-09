# Plan: Phase events and recovery
**Status:** Draft
**Task:** T50 Phase events and recovery (#50)
**PRD:** none — source of truth is issue #50@8042787; approved `qa-plan.md`@d829573
**User-visible:** no — calendar plugin events, telemetry and logs only; S1–S14 are automated ExUnit checks

## Global constraints

**Sources and scope.** Issue #50 supplies AC1–AC5. GitHub was rate-limited while this plan was written, so the controller relayed the issue text, and that text matches the QA plan's AC references. The approved QA plan defines S1–S14, and every scenario is automated. There is no PRD, architecture, or UX document. Do not extend the issue. Task 1 alone writes the failing tests for every scenario. Later tasks must not weaken those assertions. If a Task 1 assertion contradicts this plan, stop and report it instead of editing the test.

**Not user-facing.** There is no UI. No seed data, throwaway accounts, feature flags, external services, or setup command are needed. Tests start the clock supervisor themselves, check out the SQL sandbox in shared mode, and use the injected monotonic and UTC fakes in `WorldClockFixtures`. Tests use no real sleeps and no live tick cadence. Use `assert_receive` or `refute_received` only after an explicit barrier (see Task 1). Keep `checkpoint_interval_ms: :infinity` in tests.

**Verified project facts.** Checked on this worktree at `d829573`, which is base `8042787` plus QA docs.

- The definition already carries the phases. `AlchemyCalendar.Definition` has integer `dawn_start`, `day_start`, `dusk_start`, and `night_start` minute-of-day fields. `AlchemyCalendar.changeset/2` requires each field to be in `0..min(hours_per_day*minutes_per_hour - 1, int4 max)` and strictly increasing (`validate_phases/1`). `Conversion` maps a minute to `:night | :dawn | :day | :dusk` with start-inclusive bounds, and night wraps past midnight (`conversion.ex` private `phase/2`). The database has **no** check constraint on phase order. Only `hours_per_day > 0` and `minutes_per_hour > 0` are enforced, so raw SQL can store an unordered revision, and S11 uses that. **No migration and no new definition field are needed.**
- `WorldClock.Worker` is `restart: :temporary` and starts lazily, either through `start_world/3` with `{:started, state, definition, baseline}` or through `WorldClock.worker/2` with `:restore`. It caches `state`, `definition`, and the monotonic `baseline`, and replaces them only after `transact/2` commits. `change/2` returns `{:ok, view, data}` for `:checkpoint` and for each admin operation. `restore/2` reports `[:alchemy_calendar, :world_clock, :utc_jump]` and folds no offline time (T124).
- `WorldClock.Supervisor` stores resolved options in the registry meta under `:world_clock_config`. It validates each option with `validate!/4` and is started by the fixtures under the default name. `Storage` has `get/1`, `lock_clock/1`, `lock_revision/2`, `mark_used/1`, `insert/1`, `update/1`, `transaction/1`, and `rollback/1`. `WorldClockFixtures.FailingStorage` forwards undefined functions, so a new `Storage` function is proxied automatically.
- `Alchemy.Event.supported_schema_versions/0` is `[1]`. An event needs `type`, `schema_version`, `source`, and exactly one of `target`/`topic`, where a topic is an atom, and a map `payload`. `AlchemyCore.EventBus.emit/1` casts to the `{:topic, topic}` route worker. It returns `{:ok, event}`, a validation error, or `{:error, {:route_down, reason}}` when the route worker cannot be started. Terminating child `AlchemyCore.EventBus.RouteSupervisor` of `AlchemyCore.EventBus` produces that error, and `Supervisor.restart_child/2` recovers it.
- `:scheduled_systems` registrations: `module` implements `handle_event/2`, and `metadata` is `%{every: pos_integer, config: term}`. `SystemSubscription.plugin_handlers/1` turns each one into a sync `:event_handlers` registration keyed `{:scheduled_system, key}` and filtered on `%{type: :system_tick, target: {:scheduled_system, {owner, key}}}`. `SystemSubscription.event/2` builds the tick attrs. A scheduled handler runs inside the tick route worker, so it must not `dispatch` and must stay short. The core tick interval is 100 ms (`config/config.exs`).
- `apps/alchemy_calendar/test/manifest_test.exs` currently asserts `snapshot.registrations == []` and `manifest.registrations == []`. S14 makes both non-empty.

**Decisions.**

1. *Phase derivation.* A new pure module `AlchemyCalendar.Phases` is the single phase rule. `Conversion`'s private `phase/2` delegates to it, so `now/1`'s `moment.phase` and event phases cannot drift. `Phases.boundaries/1` re-validates a definition at runtime with the same rules as `validate_phases/1` (positive day length, each bound in `0..minutes_per_day-1`, strictly increasing). It returns `{:ok, [{:dawn, d}, {:day, y}, {:dusk, k}, {:night, n}]}` or `{:error, reason}`. `reason` is `:invalid_day_length`, `{:boundary_out_of_range, phase}`, or `{:unordered_boundaries, earlier_phase, later_phase}`. `Phases.crossings(boundaries, minutes_per_day, from, to)` counts boundary instants `x` with `from < x <= to` in O(4) with `Integer.floor_div` and never loops over days. It returns `nil`, or `%{crossed: n, boundary: %{phase: p, instant: x_max}}`, where `x_max` is the latest crossed boundary instant. The phase at `to` always equals `boundary.phase`. Rejected: a `phases` list field or migration on the definition. The four existing fields already express dawn/day/dusk/night, and T46 validation already orders them.
2. *Observed-boundary cursor.* Each worker's state map gains `cursor: %{revision, instant, phase}`, `pending_sync: nil | reason`, and `invalid_reported: nil | revision`. The cursor lives only in memory; it is never persisted. It is set from the committed view on worker init and after every successful admin change. It moves forward only after a `:calendar_phase_changed` emission succeeds. Invariant: `cursor.instant <= ` committed `instant_minutes`. Only `set_time` moves time backward, and `set_time` resets the cursor. Rejected: a persisted cursor column. The issue says the bus is not an event store. After a restart, `:calendar_state_synced` tells consumers to re-derive state, so a durable cursor adds a migration and buys nothing.
3. *Tick-prompted check.* `AlchemyCalendar.WorldClock.PhaseCheck` is registered in the manifest as `:scheduled_systems` key `:phase_check` with `metadata: %{every: 10}` (1 s at the 100 ms tick). On each `:system_tick` it (a) calls `WorldClock.restore_all/0` once per clock-supervisor incarnation, then (b) runs `GenServer.cast(pid, :check)` for every registered worker, and returns `:ok`. A cast keeps the tick route from waiting on database writes. A check reads `Calculation.current_instant(state, elapsed)` and writes nothing unless a boundary is crossed or a sync is pending. Ticks never advance time; time comes only from the monotonic fold (S13). Rejected: `GenServer.call` per worker from the handler, because a slow commit would time out the tick route and the scheduler would tear it down. Also rejected: letting the tick count drive time, which the issue forbids.
4. *Startup restore (controller decision, option A).* `WorldClock.restore_all/0` lists persisted world IDs through a new `Storage.list_world_ids/0` (one `SELECT world_id FROM world_clocks ORDER BY world_id`). It starts a `:restore` worker for each world not yet registered. When the list read succeeds, it records `Registry.put_meta(config.registry, :restored, true)`. A failed list read leaves the flag unset, so the next tick retries. A world whose restore fails is logged with `:restore_failed` telemetry and skipped. Lazy access retries it later. The flag lives in the registry meta, so a clock supervisor restart (a plugin restart) re-runs the restore. Each worker start, whether `:started` or `:restore`, emits `:calendar_state_synced`. Rejected: starting every worker in `WorldClock.Supervisor.init/1`, because that does database I/O during plugin boot, before migrations are guaranteed to have run, and the manifest moduledoc says boot reads nothing.
5. *Event envelopes (one topic, version 1).* Both events use `topic: :calendar`, `schema_version: 1` (the only envelope version core accepts), and `source: {:world_clock, world_id}`. The payload is the v1 contract for each type. Fields may be added, but never renamed or removed. A breaking change needs a new `type`.
   - `:calendar_phase_changed` payload: `%{world_id, revision, instant, previous_phase, phase, boundary: %{phase, instant}, crossed}`. `crossed >= 1`. `previous_phase` is `cursor.phase`. `phase` may equal `previous_phase` after a whole-cycle skip. The event is still emitted because a boundary was crossed.
   - `:calendar_state_synced` payload: `%{world_id, revision, instant, phase, paused, rate: {n, d}, reason}`. `reason` is one of `:started | :restored | :set_time | :set_rate | :pause | :resume | :rebase | :resync`. `instant`, `revision`, and `phase` come from the committed `View` (`view.instant`, `view.revision`, `view.moment.phase`).
   An admin change emits only `:calendar_state_synced`, never `:calendar_phase_changed`, even if its fold crossed a boundary. A sync means "re-derive from `now/1`", and the cursor is reset to the committed state. Rejected: separate topics per event type, because the issue asks for a single calendar topic, and consumers filter on `type`. Also rejected: a payload `version` key, which would duplicate `schema_version`.
6. *Emission after the durable write.* A phase event is emitted only after a successful `transact/2` that commits the instant it reports. A check with a crossing runs the existing `:checkpoint` change first. Then it recomputes crossings from `cursor.instant` to the committed `instant_minutes` and emits. The explicit `checkpoint/1` and the periodic `:checkpoint` timer also run phase detection after their commit, so a boundary they persist is not missed. Emission happens in the worker after commit, outside any transaction, through `config.emit`. A new supervisor option `:emit` (arity-1 function, default `&AlchemyCore.EventBus.emit/1`) is the test seam for S10 and S13.
7. *Failure handling (no persistent queue).* `Events.emit/2` wraps `config.emit` and turns `{:error, r}`, a raise, a throw, or an exit into `{:error, reason}`. It never crashes the worker. On a phase emission failure, the cursor stays where it was. On a sync failure, the worker sets `pending_sync: reason`. The next check re-derives state from the durable clock. A pending sync is handled first: commit a checkpoint, emit `:calendar_state_synced` with `reason: :resync` from the committed view, and reset the cursor. Otherwise the check computes crossings from the unchanged cursor, so it publishes *current* state once with the cumulative count. Nothing is buffered or replayed. An emission failure never rolls back or rewrites the committed row.
8. *Telemetry and logs.* Every name is prefixed `[:alchemy_calendar, :world_clock, …]`, and each logs at `:warning` with `world_id` metadata.
   - `:utc_jump` is unchanged (T48/T124). It is the "clock jump" signal.
   - `:phase_boundaries_skipped` fires when `crossed >= 2`. Measurements `%{crossed: n}`. Metadata `%{world_id, revision, previous_phase, phase, from_instant, instant}`.
   - `:invalid_definition`: measurements `%{count: 1}`, metadata `%{world_id, revision, reason}`. It fires once per revision per worker incarnation (`invalid_reported`). While the definition is invalid, the check does not write or emit.
   - `:emit_failed`: measurements `%{count: 1}`, metadata `%{world_id, type, reason}`.
   - `:check_failed`: measurements `%{count: 1}`, metadata `%{world_id, reason}`. It fires when the crossing commit fails. The cursor is unchanged and nothing is emitted.
   - `:restore_failed`: measurements `%{count: 1}`, metadata `%{world_id, reason}`, where `world_id` is `nil` when the list read failed.

**Out of scope.** Persisting the cursor; migrations; changing admin API signatures or return values; changing core (`AlchemyCore.*`, `Alchemy.Event`); weather or other consumers; seasonal or holiday events; replaying missed events; changing `world_clock_race_test.exs` or the existing T48/T124 assertions, except the two manifest `registrations` assertions S14 replaces.

## Waves

| Wave | Tasks | Gate |
| --- | --- | --- |
| 1 | 1 | The S1–S14 tests compile and fail on current code for the reasons in Task 1. The other calendar tests still pass. The edited manifest test is expected to fail. `mix compile` passes. |
| 2 | 2, 3 | `Phases`, `Events`, the `:emit` option, and `Storage.list_world_ids/0` exist with their own unit tests green. The existing calendar tests pass. S1–S14 may still fail. |
| 3 | 4 | All of `apps/alchemy_calendar/test` passes, including S1–S14. `mix compile --warnings-as-errors` passes. |
| 4 | 5 | The README and moduledocs describe the shipped contract. `mix test` (full umbrella) passes. |

### Task 1. Write failing tests for every automated scenario
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_calendar/test/world_clock_phase_event_test.exs, apps/alchemy_calendar/test/world_clock_sync_event_test.exs, apps/alchemy_calendar/test/world_clock_event_recovery_test.exs, apps/alchemy_calendar/test/manifest_test.exs, apps/alchemy_calendar/test/support/world_clock_fixtures.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13, S14

Use the QA plan's test names exactly. Every new module is `async: false`, calls `checkout_shared!/0`, uses `fake_clock/0` and `start_clocks!/2`, and passes explicit `rate: {1, 1}` (1000 ms = 1 game minute) unless stated otherwise. The fixture calendar (`CalendarFixtures.valid_attrs/0`) has a 40-minute day with boundaries dawn 5, day 10, dusk 25, night 30, so instant 0 is `:night`. Resolve unbuilt modules at runtime as the fixtures already do, so the tests compile before the implementation exists.

**Fixture additions** (`world_clock_fixtures.ex`; keep every existing helper unchanged):
- `WorldClockFixtures.CalendarSink`: an `Alchemy.EventHandler` whose `handle_event/2` sends `{:calendar_event, event}` to the pid in its config, but only for types `:calendar_phase_changed` and `:calendar_state_synced`, and returns `:ok`.
- `subscribe_calendar!/0`: `AlchemyCore.EventBus.subscribe(%{id: {:calendar_test, make_ref()}, filter: %{topic: :calendar}, mode: :sync, handler: CalendarSink, config: self()})`, with `on_exit` unsubscribe.
- `flush_calendar!/0`: the barrier. It runs `AlchemyCore.EventBus.dispatch(%{type: :calendar_test_barrier, schema_version: 1, source: :test, topic: :calendar})` and asserts `{:ok, _, _}`. The `:calendar` route then has handled every event the workers had already emitted.
- `tick!(world_ids, opts \\ [])`: calls `AlchemyCalendar.WorldClock.PhaseCheck.handle_event/2` directly with `SystemSubscription.event({:calendar, :phase_check}, 1)` built into an `%Alchemy.Event{}` (through `Alchemy.Event.new/1`) and `nil` config, and asserts `:ok`. It then calls `now!/1` for each world, so each worker has processed its `:check` cast, and finally calls `flush_calendar!/0` unless `flush: false`.
- `calendar_events/0`: drains `{:calendar_event, e}` messages already in the mailbox with `receive … after 0` and returns them. `drain_calendar!/0` discards them.
- `attach_clock_telemetry(names)`: forwards each `[:alchemy_calendar, :world_clock, name]` as `{:clock_telemetry, name, measurements, metadata}`, with `on_exit` detach.
- `WorldClockFixtures.FailingEmitter`: `mode!/1` stores `:ok | :error | :raise | :exit` in `:persistent_term` (erased `on_exit`). `emit/1` forwards to `AlchemyCore.EventBus.emit/1` in `:ok`. Otherwise it returns `{:error, :injected_emit_failure}`, raises, or exits. Pass it with `start_clocks!(clock, emit: &WorldClockFixtures.FailingEmitter.emit/1)`.
- `stop_route_supervisor!/0` and `restart_route_supervisor!/0`: `Supervisor.terminate_child`/`restart_child(AlchemyCore.EventBus, AlchemyCore.EventBus.RouteSupervisor)`. Register `on_exit` to restart it if it is still stopped.
- `worker_pid/1`: `Registry.lookup(Supervisor.registry(), world_id)`. `kill_worker!/1` monitors the pid, runs `Process.exit(pid, :kill)`, and `assert_receive {:DOWN, …}`.

In every test, call `subscribe_calendar!/0` before the action under test. Call `drain_calendar!/0` after the `:started` sync unless that sync is being asserted.

**`world_clock_phase_event_test.exs`.**
- **S1** "emits one calendar_phase_changed event when a tick-prompted check crosses a boundary": start `w-phase`. Advance 5_000 ms, then `tick!(["w-phase"])`. Expect exactly one event, with `type: :calendar_phase_changed`, `schema_version: 1`, `topic: :calendar`, and payload `%{world_id: "w-phase", revision: 1, instant: 5, previous_phase: :night, phase: :dawn, boundary: %{phase: :dawn, instant: 5}, crossed: 1}`. A second `tick!` with no elapsed time emits nothing.
- **S2** "emits nothing when a tick-prompted check finds no boundary crossed": advance 4_000. `tick!` produces no phase event. The row's `instant_minutes` is still 0, because a check that crosses nothing writes nothing.
- **S3** "emits the resulting phase once with a crossed count after skipping intermediate boundaries, and reports skipped-boundary telemetry with that count": attach `[:phase_boundaries_skipped]`. Advance 7_000, `tick!` (dawn, crossed 1, no skip telemetry), and drain. Advance 20_000 (instant 27), then `tick!`. Expect exactly one event, `previous_phase: :dawn`, `phase: :dusk`, `crossed: 2`, `boundary: %{phase: :dusk, instant: 25}`, and no `:day` event. Expect telemetry `%{crossed: 2}` with matching `world_id`, `revision`, `from_instant: 7`, and `instant: 27`. Then advance 80_000 (instant 107) and `tick!`. Expect one event with `previous_phase: :dusk`, `phase: :dusk`, `crossed: 8`, and `boundary: %{phase: :dusk, instant: 105}`, plus telemetry `crossed: 8`.
- **S4** "keeps per-world boundary cursors and events independent across two differently configured worlds": `w-a` on fixture revision 1 at `{1, 1}`. Create two revisions for `w-b`, the second with `hours_per_day: 6, minutes_per_hour: 10, dawn_start: 12, day_start: 20, dusk_start: 40, night_start: 50`, and start `w-b` on revision 2 at `rate: {2, 1}`. Advance 6_000 and `tick!(["w-a", "w-b"])`. Expect two events. `w-a`: revision 1, instant 6, dawn@5. `w-b`: revision 2, instant 12, dawn@12. Each has `crossed: 1`. Advance 4_000 and tick. `w-a` gives day@10 at instant 10, and `w-b` gives day@20 at instant 20, each with `previous_phase: :dawn`. Then `set_time("w-a", 0)` and drain its sync. Advance 1_000 and tick: no event (`w-a` 1, `w-b` 22). Advance 9_000 and tick. `w-a` gives `previous_phase: :night`, `phase: :day`, `crossed: 2`, `boundary: %{phase: :day, instant: 10}` at instant 10, because its cursor was reset. `w-b` gives `previous_phase: :day`, `phase: :dusk`, `crossed: 1`, dusk@40 at instant 40, because its cursor was not touched.
- **S11** "reports telemetry for an invalid definition at check time and emits no phase event": start `w-bad`. Then run raw SQL `UPDATE calendar_revisions SET day_start = 3 WHERE world_id = 'w-bad' AND revision = 1`, `kill_worker!`, and `now!` (restore, under `capture_log`). Attach `[:invalid_definition]` and drain. Record `clock_row/1`. Advance 6_000, then `tick!` under `capture_log`. Expect telemetry metadata `world_id: "w-bad"`, `revision: 1`, and a non-nil `reason`, plus a log line naming the world. Expect no phase event, and `clock_row/1` equals the recorded row on `instant_minutes`, remainder, and `anchor_utc`. A second `tick!` sends no second `:invalid_definition`.
- **S13** "leaves the stored instant unchanged when a tick only prompts a check": (a) Advance 6_000, then `checkpoint!` (this emits the dawn event; drain it). Record the row, `tick!` with no elapsed time, and check that the row and `now!.instant` are still 6 and no event arrives. (b) Run the clocks with `FailingEmitter` in mode `:ok`, start the world, and drain its `:started` sync. In mode `:error`, advance 6_000 and `checkpoint!`; the row is 6 and nothing was emitted. Set mode `:ok` and `tick!` with no elapsed time. Exactly one `:calendar_phase_changed` arrives (`instant: 6`, `crossed: 1`), and the row and `now!` are still 6.

**`world_clock_sync_event_test.exs`.**
- **S5** "emits calendar_state_synced on worker startup consistent with now/1": (a) `start_world("w-sync", 1, rate: {1, 1})` emits one sync with `reason: :started`, `instant: 0`, `revision: 1`, `phase: :night`, `paused: false`, and `rate: {1, 1}`. Its instant, revision, and phase equal `now!/1`'s `instant`, `revision`, and `moment.phase`. (b) Plugin-start path: start `w-s1` and `w-s2` at different rates, advance and `checkpoint!` both, `restart_clocks!(clock)`, and `subscribe_calendar!`. `tick!([], flush: true)` with no prior `now!` produces exactly one `reason: :restored` sync per world. Then each `now!/1` matches its event, and a second `tick!` emits no further sync.
- **S6** "emits calendar_state_synced on worker restart matching the restored now/1 view": advance 3_000, `checkpoint!`, drain, `kill_worker!`, then `now!` and `flush_calendar!`. Expect one sync, `reason: :restored`, `instant: 3`, equal to `now!/1`.
- **S7** "emits calendar_state_synced after a successful admin change, consistent with now/1": start with `rate: {1, 1}` and create revision 2 for the world. For each of `set_time(17)`, `set_rate({2, 1})`, `pause`, `resume`, and `rebase(2)`, take the returned `{:ok, view}`, `flush_calendar!`, and expect exactly one sync whose `reason` is the operation (`:set_time`, `:set_rate`, `:pause`, `:resume`, `:rebase`) and whose `instant`, `revision`, `phase`, `paused`, and `rate` equal the returned view and a following `now!/1`. No `:calendar_phase_changed` arrives (`set_time(17)` crosses dawn and day, but admin changes only sync).
- **S8** "emits no calendar_state_synced after a rejected admin change": start the clocks with `before_commit: before_commit_hook()`. Each of `set_time(-1)`, a second `pause` (`:already_paused`), `rebase(99)` (`:unknown_revision`), `now("missing")`, and `set_time(9)` with `arm_rollback!(true)` (`:injected_commit_failure`) returns an error. After `flush_calendar!`, no sync arrived for that call, and `now!/1` equals the view from before the call.

**`world_clock_event_recovery_test.exs`.**
- **S9** "reports a failed emission via telemetry and recovers on the next check by re-deriving and emitting current state, without losing or resetting durable time": attach `[:emit_failed]`. (a) Advance 6_000 and `stop_route_supervisor!`. `tick!(["w-r"], flush: false)` under `capture_log` gives telemetry `type: :calendar_phase_changed` with `reason` matching `{:route_down, _}`. The row now holds the committed instant 6: the commit happened and was not rolled back. `restart_route_supervisor!`, then `tick!` with no elapsed time. Exactly one phase event arrives (`previous_phase: :night`, `phase: :dawn`, `instant: 6`, `crossed: 1`), and the row is still 6. (b) Stop the route supervisor again. `set_time("w-r", 20)` returns `{:ok, _}`, and telemetry reports `type: :calendar_state_synced`. Restart the route supervisor, advance 2_000, and `tick!`. Exactly one sync arrives with `reason: :resync` and `instant: 22`, which is the current state rather than the missed `:set_time` copy. The row is 22, and `now!/1` matches.
- **S10** "keeps the worker alive and its cursor correct after a stubbed emission failure": run the clocks with `FailingEmitter` in mode `:ok`, then start the world and drain. Only then switch modes, because a failed `:started` sync would set `pending_sync`. Mode `:raise`: advance 6_000 and `tick!`. The worker pid is unchanged and `:emit_failed` fires. Mode `:exit`: same result. Mode `:error`: advance 20_000 (instant 26) and `tick!`, and `:emit_failed` fires again. Mode `:ok`: `tick!` with no elapsed time gives exactly one event with `previous_phase: :night`, `phase: :dusk`, `instant: 26`, `crossed: 3`, `boundary: %{phase: :dusk, instant: 25}`. The pid is still the original.
- **S12** "pairs a UTC-jump anomaly report with a consistent state-synced event and correct phase handling": attach `utc_jump` (existing helper). Advance 3_000, `checkpoint!`, `stop_clocks!`, `advance_utc(clock, -60_000)`, `start_clocks!`, `subscribe_calendar!`, and `now!` under `capture_log`. Expect `utc_jump` with `direction: :backward` and one sync `reason: :restored, instant: 3, phase: :night`. `tick!` brings no phase event. Then `stop_clocks!`, `advance_utc(clock, (2 * 86_400 + 30) * 1000)`, `start_clocks!`, `subscribe_calendar!`, and `now!`: expect a `:forward` report, a sync at instant 3, and no phase event. Then advance monotonic 2_000 and `tick!`. Exactly one phase event arrives, dawn@5 with `crossed: 1`.

**`manifest_test.exs`.** In the existing test, replace only the two `registrations == []` assertions. Expect `snapshot.registrations` and `manifest.registrations` to each equal one `%Alchemy.Plugin.Registration{type: :scheduled_systems, key: :phase_check, owner: :calendar, module: AlchemyCalendar.WorldClock.PhaseCheck, contract_version: Alchemy.Plugin.contract_version(), metadata: %{every: 10}}`, resolving the module at runtime. Keep every other assertion.
- **S14** "registers the phase-check scheduled system with the tick scheduler and reaches it on a dispatched tick": `SystemSubscription.plugin_handlers(snapshot.registrations)` returns one `:event_handlers` registration with key `{:scheduled_system, :phase_check}`, `metadata.mode == :sync`, and `metadata.filter == %{type: :system_tick, target: {:scheduled_system, {:calendar, :phase_check}}}`. `SystemSubscription.plugin_bus_id(:calendar, :phase_check) == {:plugin, :calendar, {:scheduled_system, :phase_check}}`. Subscribe a runtime subscription with that filter, `handler`, and `config` under a test id, and register `on_exit` unsubscribe. Do not call `install_plugin_handlers/1`. Check out the sandbox, start the clocks, start a world at `{1, 1}`, `subscribe_calendar!`, drain, and advance 6_000. Then `EventBus.dispatch(SystemSubscription.event({:calendar, :phase_check}, 1))` returns `{:ok, _, [{_id, :ok}]}`. `now!` and `flush_calendar!` follow, and exactly one dawn `:calendar_phase_changed` arrives.

Run the five files. Every new test fails on current code with an assertion failure or an `UndefinedFunctionError` for `PhaseCheck`, never with a compile error. The other calendar tests stay green; the edited manifest test fails on `registrations`. `mix compile` passes.

### Task 2. Add the pure phase module
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_calendar/lib/alchemy_calendar/phases.ex, apps/alchemy_calendar/lib/alchemy_calendar/conversion.ex, apps/alchemy_calendar/test/phases_test.exs
**Covers:** S3, S4, S11

Write `phases_test.exs` first. Then implement `AlchemyCalendar.Phases` as Decision 1 describes: `boundaries/1`, `phase_of_minute(boundaries_or_definition, minute_of_day)`, `minutes_per_day/1`, and `crossings/4`.
- `crossings/4` requires `to >= from`. For each boundary `{p, b}`, its count is `floor_div(to - b, m) - floor_div(from - b, m)`, and its latest instant is `floor_div(to - b, m) * m + b`. Sum the counts. Pick the boundary with the greatest latest instant among those with a positive count.
- Unit-test it on the fixture day: 0→5 is dawn/1, 0→4 is `nil`, 7→27 is dusk@25/2, 27→107 is dusk@105/8, and 5→5 is `nil`. Use a day where `dawn_start == 0`. Use a huge jump, such as `10**15` minutes, to show the arithmetic is O(1).
- Unit-test `boundaries/1` on each `reason`.
- Show that `phase_of_minute` agrees with `Conversion.convert/2`'s `phase` for every minute of the fixture day.

Change `Conversion`'s private `phase/2` to call `Phases.phase_of_minute/2` without changing its results. `conversion_test.exs` must stay green. Do not touch the world clock files.

### Task 3. Add event builders, safe emission, reporters, the `:emit` option and world listing
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_calendar/lib/alchemy_calendar/world_clock/events.ex, apps/alchemy_calendar/lib/alchemy_calendar/world_clock/supervisor.ex, apps/alchemy_calendar/lib/alchemy_calendar/world_clock/storage.ex, apps/alchemy_calendar/test/world_clock_events_test.exs
**Covers:** S5, S9, S10, S12

`AlchemyCalendar.WorldClock.Events` is a module of functions with no process.
- `topic/0` returns `:calendar`.
- `phase_changed(world_id, revision, instant, previous_phase, crossing)` and `state_synced(world_id, view, reason)` return the attrs maps from Decision 5.
- `emit(config, attrs)` calls `config.emit`. It returns `:ok` on `{:ok, _}`. On `{:error, r}`, any other return, a raise, a throw, or an exit, it returns `{:error, reason}` and calls `report_emit_failed/3`.
- `report_skipped(metadata, crossed)`, `report_invalid_definition/3`, `report_emit_failed/3`, `report_check_failed/2`, and `report_restore_failed/2` each run `:telemetry.execute` with the names, measurements, and metadata of Decision 8 and log one `Logger.warning` with `world_id:` metadata.

Add the `:emit` option to `WorldClock.Supervisor`: default `&AlchemyCore.EventBus.emit/1`, validated with `is_function(&1, 1)`, and documented in the moduledoc option list. Add `Storage.list_world_ids/0` (`SELECT world_id … ORDER BY world_id`) with `@doc` and `@spec`.

In `world_clock_events_test.exs`, check that:
- the builders pass `Alchemy.Event.new/1` and carry the exact payload keys;
- each failure shape becomes `{:error, _}` and fires one `:emit_failed` event;
- each reporter emits its exact telemetry name;
- `list_world_ids/0` returns the sorted IDs.

Do not edit `worker.ex`.

### Task 4. Wire phase detection, sync emission, recovery and the scheduled system
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 2, 3
**Files:** apps/alchemy_calendar/lib/alchemy_calendar/world_clock/worker.ex, apps/alchemy_calendar/lib/alchemy_calendar/world_clock/phase_check.ex, apps/alchemy_calendar/lib/alchemy_calendar/world_clock.ex, apps/alchemy_calendar/lib/alchemy_calendar/manifest.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13, S14

**Worker** (Decisions 2, 6, and 7):
- `ready/5` also takes the committed view and a sync reason. It sets `cursor` from the view, then emits `Events.state_synced(…, :started | :restored)` after init's commit. For a restore, `report_utc_jump/2` runs first. On failure it sets `pending_sync`. Emitting from `init/1` is allowed because the commit has already succeeded.
- After a successful admin `{:change, op}`, emit a sync with `reason` equal to the operation name (`:rebase` for `{:rebase, _}`) and reset the cursor and `invalid_reported`. A failed change emits nothing and leaves the data unchanged.
- After a successful `:checkpoint` (call or timer), run `observe/1`:
  - If `pending_sync` is set, emit a sync with `:resync` from the committed view and reset the cursor.
  - If `Phases.boundaries/1` fails, report once per revision.
  - Otherwise compute `crossings(cursor.instant, state.instant_minutes)`. If there are any, report skipped boundaries when `crossed >= 2`, emit the phase event, and move the cursor only on `:ok`.
- `handle_cast(:check, data)`:
  - With a pending sync, run `change(data, :checkpoint)`, then `observe`.
  - With an invalid definition, report once and return, without writing.
  - When `crossings(cursor.instant, Calculation.current_instant(state, elapsed))` is `nil`, do nothing.
  - Otherwise run `change(data, :checkpoint)` and then `observe`. If that change fails, call `report_check_failed`, leave the cursor alone, and emit nothing.

Never emit inside `transact/2`. Update the `@moduledoc` for events and the cursor.

**`PhaseCheck`** (Decisions 3 and 4): `@behaviour Alchemy.EventHandler`. `handle_event(%Alchemy.Event{type: :system_tick}, config)` resolves the supervisor name from `config[:supervisor]`, defaulting to `AlchemyCalendar.WorldClock.Supervisor`. It returns `:ok` without work when the supervisor is not running, which is the `ArgumentError` from `config/1`. Otherwise it calls `WorldClock.restore_all/0` and casts `:check` to every pid from `Registry.select(registry, [{{:_, :"$1", :_}, [], [:"$1"]}])`. It always returns `:ok`. Any other event returns `:ok`.

**`WorldClock.restore_all/0`** (public, `@doc` included): do nothing when `Registry.meta(registry, :restored)` is `{:ok, true}`. Otherwise `list_world_ids/0`, with storage errors rescued into `report_restore_failed(nil, reason)` and the flag left unset. Run `start_worker(config, id, :restore)` for each unregistered ID, and report and skip a failed one. Then `Registry.put_meta(registry, :restored, true)`.

**Manifest:** add `registrations: [%Alchemy.Plugin.Registration{type: :scheduled_systems, key: :phase_check, owner: :calendar, module: AlchemyCalendar.WorldClock.PhaseCheck, contract_version: Alchemy.Plugin.contract_version(), metadata: %{every: 10}}]`.

Do not edit tests. Run all of `apps/alchemy_calendar/test`, including `world_clock_race_test.exs` and the T48/T124 files. Everything passes, and `mix compile --warnings-as-errors` is clean.

### Task 5. Document the event contract
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 4
**Files:** apps/alchemy_calendar/README.md
**Covers:** S1, S5, S9, S14

Add a "Phase and sync events" section to the README covering:
- the `:calendar` topic, `schema_version: 1`, and both payloads with every field and `reason` value;
- that ticks only prompt checks: about 1 s at the default cadence, `every: 10`;
- the first-tick restore of persisted clocks;
- that admin changes emit only a sync;
- that a sync means "call `AlchemyCalendar.now/1`";
- that there is no queue or replay, and recovery happens on the next check;
- the six telemetry event names with their measurements and metadata.

Update the README sentence that says workers start only lazily. Change no code. Run `mix test` for the full umbrella once and report the result.
