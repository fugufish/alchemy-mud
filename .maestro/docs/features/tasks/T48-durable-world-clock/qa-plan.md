# QA Plan: Durable world clock
**Status:** Approved
**Task:** T48 Durable world clock (#48)
**PRD:** none — source of truth is issue #48@04ad524

## Scenarios

| Id | Scenario | Source | Mode | User-facing | Test |
| --- | --- | --- | --- | --- | --- |
| S1 | Starting a world clock persists its game instant, UTC anchor, selected calendar revision, per-world rate and pause state in plugin-owned storage; the worker re-anchors after restart and resetting the core scheduler tick count does not reset or derive game time from ticks | AC1 | automated | n | apps/alchemy_calendar/test/world_clock_test.exs — "restores the saved anchor across worker restart and ignores core tick resets" |
| S2 | With offline advancement enabled, a stopped clock restarted after a deterministic UTC interval advances by elapsed time times the configured rate, persists the new UTC anchor, and starts from that instant; rate and epoch are independently configurable for each world | AC1 | automated | n | apps/alchemy_calendar/test/world_clock_test.exs — "advances offline from UTC anchor and applies per-world rate and epoch" |
| S3 | A running clock queried after a skipped or delayed scheduler tick reports elapsed monotonic time at its configured rate and is at least its previous game instant; tick count and tick delivery frequency do not affect the result | AC2 | automated | n | apps/alchemy_calendar/test/world_clock_test.exs — "uses monotonic elapsed time across delayed and skipped scheduler ticks without moving backward" |
| S4 | `now/1` returns one coherent view containing game instant, structured date, weekday, season and phase converted with the world's selected calendar revision; setting instant zero maps to day one of that world's configurable calendar epoch | AC2 | automated | n | apps/alchemy_calendar/test/world_clock_test.exs — "returns game instant and structured calendar view at the configured epoch" |
| S5 | `now/1` queried for an unknown world returns an explicit unknown-world error and does not create clock, epoch, or calendar-revision rows | AC4 | automated | n | apps/alchemy_calendar/test/world_clock_test.exs — "returns unknown-world without creating clock state" |
| S6 | Valid `set_time`, `pause`, `resume`, `set_rate` and explicit calendar-revision rebase requests each commit the new state and UTC anchor atomically and return the resulting `now/1` view reflecting the change | AC3 | automated | n | apps/alchemy_calendar/test/world_clock_admin_test.exs — "commits each valid admin operation atomically and returns the resulting view" |
| S7 | Invalid set_time, pause/resume, rate or rebase input returns a validation error and leaves the persisted clock fields and calendar revision unchanged | AC3 | automated | n | apps/alchemy_calendar/test/world_clock_admin_test.exs — "rejects invalid admin requests without changing persisted state" |
| S8 | `set_time` may explicitly move a world's game instant backward; after re-anchoring, ordinary running advances from the new instant and does not reverse it | AC3 | automated | n | apps/alchemy_calendar/test/world_clock_admin_test.exs — "allows explicit backward set_time and then advances monotonically" |
| S9 | When persisted state cannot be loaded or written, clock startup or an admin change returns a visible storage error and never silently creates a new epoch or reports a successful state change | AC4 | automated | n | apps/alchemy_calendar/test/world_clock_storage_test.exs — "surfaces unavailable storage without creating a replacement epoch" |
| S10 | On startup, a backward UTC movement yields zero offline elapsed time, preserves the prior game instant, clamps the anchor calculation, and reports the clock anomaly for operator review | AC5 | automated | n | apps/alchemy_calendar/test/world_clock_test.exs — "clamps and reports a backward UTC jump on restart" |
| S11 | On startup, an unusually large forward UTC movement follows the approved UTC-anchor offline policy and emits a reportable anomaly containing the world and elapsed interval for operator review | AC5 | automated | n | apps/alchemy_calendar/test/world_clock_test.exs — "reports a large forward UTC jump for review" |
| S12 | The default configuration initializes game instant zero at day one of the configured per-world epoch and advances at one game minute per real second; an explicit per-world rate or epoch overrides only that world | AC1 | automated | n | apps/alchemy_calendar/test/world_clock_test.exs — "applies default rate and epoch while isolating per-world overrides" |
| S13 | Each clock test injects deterministic monotonic and UTC clock sources and proves running elapsed time uses the monotonic source while offline elapsed time uses UTC; advancing either source independently cannot make test outcomes timing-dependent | AC1 | automated | n | apps/alchemy_calendar/test/world_clock_test.exs — "uses injected monotonic and UTC sources for running and offline calculations" |
| S14 | A transaction failure during an admin operation that touches the anchor and state rolls back all fields together; subsequent `now/1` observes the pre-operation state | AC3 | automated | n | apps/alchemy_calendar/test/world_clock_admin_test.exs — "rolls back the whole state and anchor when an atomic admin commit fails" |

## Risk areas

- **Clock-source separation and determinism.** Running elapsed time must use a monotonic source while restart/offline elapsed time uses UTC. Inject both sources so tests can advance each independently; real sleeps or implicit system-clock reads can make boundary tests flaky and conceal accidental source mixing.
- **UTC discontinuities.** A backward UTC jump must clamp offline elapsed to zero and be observable as an operator report. Large-forward classification needs an explicit threshold and must not accidentally discard approved offline advancement while emitting the report.
- **Atomic re-anchoring.** Every successful admin action must persist state and the UTC anchor in one transaction. Inject a write/commit failure after partial work to prove rollback, including rebase and revision-lock interactions.
- **Monotonicity versus explicit set_time.** Normal reads and restart recovery must never move backward, while authorized `set_time` is an explicit exception. Ensure the new anchor resets the running baseline so the next ordinary read cannot undo the requested time.
- **No implicit world creation.** Unknown worlds and unavailable storage must remain distinct explicit errors. Startup recovery must never turn missing/unreadable persisted data into a fresh epoch that appears valid.
- **Calendar revision consistency.** The instant, revision, and converted structured view must come from a coherent snapshot. Rebase must be explicit and retain transactional behavior; historical conversion under prior revisions should remain stable.
- **Config isolation.** The one-minute-per-second rate and epoch are defaults only. Verify per-world overrides do not bleed into other worlds and that instant zero maps to the configured epoch's first day.

## Not user-facing

This task exposes a plugin API and admin operations without a UI. All scenarios are automated library and storage checks, so no Sign-off readiness section is needed.
