# Sign-off: T48 durable world clock
**Feature:** T48 durable world clock (#48)
**Readiness:** Unverified

| Id | Scenario | Mode | User-facing | QA | User | Note |
|---|---|---|---|---|---|---|
| S1 | Starting a world clock persists its game instant, UTC anchor, selected calendar revision, per-world rate and pause state in plugin-owned storage; the worker re-anchors after restart and resetting the core scheduler tick count does not reset or derive game time from ticks | automated | n | Pass |  |  |
| S2 | With offline advancement enabled, a stopped clock restarted after a deterministic UTC interval advances by elapsed time times the configured rate, persists the new UTC anchor, and starts from that instant; rate and epoch are independently configurable for each world | automated | n | Pass |  |  |
| S3 | A running clock queried after a skipped or delayed scheduler tick reports elapsed monotonic time at its configured rate and is at least its previous game instant; tick count and tick delivery frequency do not affect the result | automated | n | Pass |  |  |
| S4 | `now/1` returns one coherent view containing game instant, structured date, weekday, season and phase converted with the world's selected calendar revision; setting instant zero maps to day one of that world's configurable calendar epoch | automated | n | Pass |  |  |
| S5 | `now/1` queried for an unknown world returns an explicit unknown-world error and does not create clock, epoch, or calendar-revision rows | automated | n | Pass |  |  |
| S6 | Valid `set_time`, `pause`, `resume`, `set_rate` and explicit calendar-revision rebase requests each commit the new state and UTC anchor atomically and return the resulting `now/1` view reflecting the change | automated | n | Pass |  |  |
| S7 | Invalid set_time, pause/resume, rate or rebase input returns a validation error and leaves the persisted clock fields and calendar revision unchanged | automated | n | Pass |  |  |
| S8 | `set_time` may explicitly move a world's game instant backward; after re-anchoring, ordinary running advances from the new instant and does not reverse it | automated | n | Pass |  |  |
| S9 | When persisted state cannot be loaded or written, clock startup or an admin change returns a visible storage error and never silently creates a new epoch or reports a successful state change | automated | n | Pass |  |  |
| S10 | On startup, a backward UTC movement yields zero offline elapsed time, preserves the prior game instant, clamps the anchor calculation, and reports the clock anomaly for operator review | automated | n | Pass |  |  |
| S11 | On startup, an unusually large forward UTC movement follows the approved UTC-anchor offline policy and emits a reportable anomaly containing the world and elapsed interval for operator review | automated | n | Pass |  |  |
| S12 | The default configuration initializes game instant zero at day one of the configured per-world epoch and advances at one game minute per real second; an explicit per-world rate or epoch overrides only that world | automated | n | Pass |  |  |
| S13 | Each clock test injects deterministic monotonic and UTC clock sources and proves running elapsed time uses the monotonic source while offline elapsed time uses UTC; advancing either source independently cannot make test outcomes timing-dependent | automated | n | Pass |  |  |
| S14 | A transaction failure during an admin operation that touches the anchor and state rolls back all fields together; subsequent `now/1` observes the pre-operation state | automated | n | Pass |  |  |
