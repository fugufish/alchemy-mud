# QA Plan: World clock freeze while offline, 4x default rate
**Status:** Approved
**Task:** T124 World clock freeze while offline, 4x default rate (#124)
**PRD:** none — source of truth is issue #124@4fc62be

## Scenarios

| Id | Scenario | Source | Mode | User-facing | Test |
| --- | --- | --- | --- | --- | --- |
| S1 | Restarting a world clock after any elapsed real UTC time, running or paused, resumes from the exact last persisted instant and remainder with no advancement and no jump | AC1 | automated | n | apps/alchemy_calendar/test/world_clock_test.exs — "freezes game time across a restart regardless of elapsed UTC" |
| S2 | A backward or forward UTC movement observed at restart applies zero offline elapsed in both directions and re-anchors the clock to the observed UTC without moving the persisted instant | AC1 | automated | n | apps/alchemy_calendar/test/world_clock_test.exs — "clamps offline elapsed to zero on both backward and forward UTC jumps at restart" |
| S3 | A large forward UTC jump at restart is still classified and reported via telemetry and a log warning for operator review, while the persisted instant and remainder are unchanged | AC1 | automated | n | apps/alchemy_calendar/test/world_clock_test.exs — "reports a large forward UTC jump at restart without advancing game time" |
| S4 | `Calculation`'s UTC-jump helper no longer produces nonzero offline elapsed for any interval; it only classifies the interval and returns a report for forward intervals past the configured threshold | AC1 | automated | n | apps/alchemy_calendar/test/world_clock_calculation_test.exs — "classifies UTC jumps for reporting without producing nonzero offline elapsed" |
| S5 | A world started without an explicit rate defaults to 4x real time, i.e. rate `{1, 15}` game minutes per real second, so one real day of running time advances four game days | AC2 | automated | n | apps/alchemy_calendar/test/world_clock_test.exs — "applies the 4x default rate equal to one game day per six real hours" |
| S6 | An explicit per-world rate overrides the 4x default and stays isolated from other worlds, which keep the default | AC2 | automated | n | apps/alchemy_calendar/test/world_clock_test.exs — "applies default rate and epoch while isolating per-world overrides" |
| S7 | Monotonic elapsed time, not UTC, still governs running game time across delayed or skipped scheduler ticks, with injected monotonic and UTC sources kept independent | AC3 | automated | n | apps/alchemy_calendar/test/world_clock_test.exs — "uses monotonic elapsed time across delayed and skipped scheduler ticks without moving backward" |
| S8 | Per-world clock processes, the 1 s checkpoint timer, and every admin operation (`set_time`, `pause`, `resume`, `set_rate`, rebase) still commit atomically and return the resulting view after offline advancement is removed | AC3 | automated | n | apps/alchemy_calendar/test/world_clock_admin_test.exs — "commits each valid admin operation atomically and returns the resulting view" |
| S9 | Existing clock, calculation, admin, and storage tests that assumed the old `{1, 1}` default rate or nonzero offline advancement are updated to the frozen-offline, 4x-default policy, with no stale assertion left referring to UTC-anchor offline advancement | AC4 | automated | n | apps/alchemy_calendar/test/world_clock_test.exs, world_clock_calculation_test.exs, world_clock_admin_test.exs, world_clock_storage_test.exs — full suite green under `mix test` |
| S10 | The app README's "Time, restart, and offline behavior" section documents the freeze-while-offline policy, states the 4x default, and no longer claims that progress since the last checkpoint is recovered from UTC on restart | AC4 | manual | n | n/a |

## Risk areas

- **Dead or half-removed offline-advancement code.** `large_forward_utc_seconds` and the jump classification must become report-only; any lingering code path that still folds a nonzero elapsed value from a UTC delta (in `Calculation.fold`/`offline_elapsed` or `Worker.restore`) would silently reintroduce offline advancement.
- **Stale default-rate expectations.** `world_clock_admin_test.exs:281` and `world_clock_storage_test.exs:44` (and any other fixture) hardcode `{1, 1}`. Missing one leaves a false-passing regression that doesn't reflect the new 4x default.
- **Anchor drift across repeated restarts.** Even though offline elapsed is now always zero, `anchor_utc` must still re-anchor to the observed UTC on each restart; failing to update it would make the next restart's jump classification measure from a stale anchor and misreport normal downtime as an ever-growing jump.
- **Rational-rate precision at the new default.** `{1, 15}` has a different denominator than `{1, 1}`; verify `Calculation.advance/4` still reduces the fractional remainder correctly and that bigint overflow bounds aren't affected by the smaller numerator.
- **Paused-world interaction.** Pause already froze game time before this change; confirm the new always-zero offline elapsed doesn't change paused-world restart behavior in a way that duplicates or conflicts with the existing pause fold-zero path.
- **Documentation drift beyond the README.** `WorldClock`'s and `Worker`'s own moduledocs describe the old UTC-anchor offline-advancement behavior (e.g. "after a restart it advances by the UTC time elapsed since its last persisted anchor"); these need the same correction as the README or they become a second source of stale guidance.

## Not user-facing

This task changes a plugin API, its internal clock worker, and documentation, with no UI. All scenarios are automated library/calculation checks plus one manual documentation review, so no Sign-off readiness section is needed.
