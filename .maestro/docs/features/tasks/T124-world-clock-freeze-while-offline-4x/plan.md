# Plan: World clock freeze while offline, 4x default rate
**Status:** Approved
**Task:** T124 World clock freeze while offline, 4x default rate (#124)
**PRD:** none — source of truth is issue #124@4fc62be; approved `qa-plan.md`@984df00
**User-visible:** no — plugin clock policy and docs only; S1–S9 are automated and S10 is a manual README review

## Global constraints

**Sources and scope.** Issue #124 supplies AC1–AC4. The owner's decision supersedes the offline-advancement and `{1, 1}` default quoted in the T48 plan: while the node is down, game time does not advance; restart resumes from the last persisted instant and remainder with no jump; the default rate is 4× real time, `{1, 15}` game minutes per real second. The approved QA plan defines S1–S10. There is no PRD, architecture, or UX document. Do not extend the issue. Task 1 alone writes the failing tests for every automated scenario. Later tasks preserve those assertions.

**Not user-facing.** No UI. No seed data, throwaway accounts, feature flags, external services, stubs, or setup command. S10 needs no sign-off readiness section. Tests already start the clock supervisor themselves and call `Alchemy.TestSupport.setup_database!/1` from the calendar app's `test_helper.exs`. Keep `checkpoint_interval_ms: :infinity`, `WorldClock.checkpoint/1`, and the injected monotonic and UTC fakes. No real sleeps.

**Verified project facts.** Checked on this worktree at `984df00`.

- The product default is the `rate:` option of `start_world/3`, applied in `WorldClock.validate_opts/1` by `Keyword.validate(opts, epoch_year: 1, rate: {1, 1})`. `start_world/3` always writes `rate_numerator` and `rate_denominator` on the inserted row.
- `priv/repo/migrations/20261209004800_create_world_clocks.exs` defines both rate columns as `bigint, null: false` with `> 0` checks and no column default. No migration is required. Existing rows keep the rate they stored.
- `State`'s Ecto field defaults (`rate_numerator: 1`, `rate_denominator: 1`) apply only when a changeset omits those keys. `start_world/3` never omits them. Leave the schema defaults and `mix.exs` `:large_forward_utc_seconds` (`86_400`) unchanged.
- `Calculation.offline_elapsed/3` returns `{elapsed_ms, report | nil}`. A backward delta returns `{0, backward report}`. A forward delta at or under the threshold returns `{delta_ms, nil}`. A forward delta strictly above `threshold_seconds * 1000` returns `{delta_ms, forward report}`. A 1500 µs forward step currently returns `{1, nil}` because the diff is taken in milliseconds.
- `Worker.restore/2` folds that elapsed value once, then `write/5` sets `anchor_utc` to the observed UTC and `report_utc_jump/2` emits `[:alchemy_calendar, :world_clock, :utc_jump]` plus a Logger warning. The forward branch of the warning says the full offline time was applied. Running elapsed, pause, the 1000 ms checkpoint, and admin transactions do not call `offline_elapsed/3`.
- `WorldClock`'s moduledoc and `start_world/3` `@doc`, `Worker`'s moduledoc, and `README.md` "Time, restart, and offline behavior" describe UTC-anchor advancement. README line 205 says progress since the last checkpoint is recovered from UTC. `Supervisor`'s `:utc_now` option says it is for UTC anchors and offline time.
- Test calendars from `CalendarFixtures` use `hours_per_day: 4` and `minutes_per_hour: 10`, so one fixture day is 40 game minutes. The 4× identity assumes a 24×60 day of 1440 game minutes. `{1, 15}` is 4 game minutes per real minute: 15 real seconds is 1 game minute, 6 real hours (`21_600_000` ms) is 1440 game minutes, and one real day (`86_400_000` ms) is 5760 game minutes, which is four 1440-minute days.
- `.maestro/config.yml` `roles` lists only `dev` and `qa`. `maestro feature check` rejects any other role. The documentation task is README and moduledoc work; its Role is `dev` so the check accepts it.

**Decisions.**

- `offline_elapsed/3` stays the classifier. It always returns elapsed `0`. It still returns a `:backward` report for `delta_ms < 0` and a `:forward` report only when `delta_ms > threshold_seconds * 1000`. Exactly the threshold stays unreported. `delta_seconds` still truncates toward zero. Do not change `advance/4` or the paused short-circuit in `fold/2`; those still govern running time and paused admin folds.
- `Worker.restore/2` keeps its transaction: lock, fold the (now zero) elapsed value, re-anchor `anchor_utc` to the observed UTC, commit, then report. Do not skip the write. A paused restore still re-anchors and still reports a qualifying jump, and still does not advance. The warning keeps the world id, direction, delta, and threshold, and says that no game time was applied for both directions.
- The default rate change is only `rate: {1, 15}` in `validate_opts/1`. An explicit `rate:` still overrides it per world. Worlds already stored at `{1, 1}` are unchanged.
- Tests that exist to prove admin fold arithmetic or monotonic `set_time` pass an explicit `rate: {1, 1}` and do not call that rate the default. Tests that start a world without `rate:` and then assert a rate or a minute count expect `{1, 15}` and the 15-second minute.
- Every task is tier `pool`. None needs a larger model.

**Out of scope.** Migrations, rate backfill, schema field defaults, the large-forward threshold value, checkpoint interval, supervision, admin API signatures, edits to `world_clock_race_test.exs` (it starts at instant 0 and never asserts a rate or an offline delta; Task 2 still runs it), and the core tick scheduler.

**Rejected.** A migration or column default, because the columns have no default and `start_world/3` writes both rate fields. Changing only the Ecto field defaults, because `validate_opts/1` would still insert `{1, 1}`. Deleting `offline_elapsed/3` or the restore write, because jump classification and `anchor_utc` re-anchoring still have to happen or the next restart measures from a stale anchor. Splitting the calculation edit and the default-rate edit into parallel tasks: the files are disjoint, but this is one policy change and the integration tests go green only when both land.

## Waves

| Wave | Tasks | Gate |
| --- | --- | --- |
| 1 | 1 | S1–S9 tests compile and the new policy assertions fail on current code for the reasons in Task 1. `mix compile` passes. |
| 2 | 2 | The four world-clock files from Task 1 and `world_clock_race_test.exs` pass, including S1–S9. `mix compile` passes. |
| 3 | 3 | README and the named moduledocs match the shipped policy. `mix test` passes. |

### Task 1. Write failing tests for every automated scenario
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_calendar/test/world_clock_test.exs, apps/alchemy_calendar/test/world_clock_calculation_test.exs, apps/alchemy_calendar/test/world_clock_admin_test.exs, apps/alchemy_calendar/test/world_clock_storage_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9

Use the QA plan's test names. Keep the existing fake clocks, sandbox checkout, and explicit `checkpoint/1`. Do not edit `world_clock_fixtures.ex` or `world_clock_race_test.exs`. Leave "restores the saved anchor across worker restart and ignores core tick resets": it uses explicit `rate: {2, 1}` and a backward jump, and its instant, remainder, and re-anchor assertions already match the new policy.

**S1.** Add "freezes game time across a restart regardless of elapsed UTC". With explicit `rate: {1, 1}`, checkpoint a nonzero remainder (1500 ms → instant 1, remainder `{1, 2}`), advance monotonic time past that checkpoint, stop, move UTC forward, and restart. `now/1` and the row return that checkpoint instant and remainder, not the unpersisted monotonic progress and not the UTC delta. `anchor_utc` is the observed UTC. Repeat for a paused clock, including a UTC jump past `86_400` seconds: instant, remainder, and `paused: true` are unchanged, and the anchor moves.

**S2.** Replace "clamps and reports a backward UTC jump on restart" with "clamps offline elapsed to zero on both backward and forward UTC jumps at restart". Pass explicit `rate: {1, 1}` and comment that this rate is not the default. The existing numbers only hold at that rate: 2500 ms checkpoints instant 2 with remainder `{1, 2}`, the unpersisted read is 12, the carried half minute plus 1500 ms is instant 4, and the later checkpoint is instant 62. Backward still reports `[:alchemy_calendar, :world_clock, :utc_jump]` with `direction: :backward` and preserves instant and remainder. A forward jump at or under the threshold adds zero, does not report, and re-anchors. The old assertion that a 10-second forward UTC interval moves instant 62 to 72 becomes: the instant stays at the checkpoint. Delete "advances offline from UTC anchor and applies per-world rate and epoch"; per-world rate and epoch stay in S6.

**S3.** Replace "reports a large forward UTC jump for review" with "reports a large forward UTC jump at restart without advancing game time". Exactly `86_400` seconds does not report and does not advance. A jump of `2 * 86_400 + 30` seconds, running and paused, reports one event per world with the existing metadata (`direction: :forward`, `delta_seconds` equal to the jump, `threshold_seconds` 86_400) and a log line that contains the world id. Instant and remainder stay at the checkpoint. `refute` the log containing "full offline time was applied". After that restore, stop, advance UTC by 1000 ms, and start again: the instant is still frozen, the anchor is the newer UTC, and no jump event fires. A missed re-anchor would still look like a multi-day jump.

**S4.** In `world_clock_calculation_test.exs`, replace the `offline_elapsed/3` examples with "classifies UTC jumps for reporting without producing nonzero offline elapsed". Every interval returns elapsed `0`. Keep the report maps for backward and for forward-above-threshold, including a 1500 µs forward step as `{0, nil}` rather than `{1, nil}`. Rename "one real second at the default rate is one game minute" so `{1, 1}` is an explicit rate, not the product default. Leave the other `advance/4` examples. Add one example that `advance(0, {0, 1}, 15_000, {1, 15})` returns `{:ok, {1, {0, 1}}}` and that 1 ms at `{1, 15}` carries `{1, 15_000}`. That example passes on current `advance/4`; S4's elapsed assertions do not.

**S5.** Add "applies the 4x default rate equal to one game day per six real hours". Create the revision with `hours_per_day: 24` and `minutes_per_hour: 60` (the fixture's 40-minute day is the wrong yardstick; its phase bounds still sit inside a 1440-minute day, and its months cover day index 4). `start_world/3` with no `rate:` persists `{1, 15}`. From instant 0, 15_000 monotonic ms yields instant 1, `21_600_000` ms yields instant 1440, and `86_400_000` ms yields instant 5760. Assert those instants through `expected_moment/4`. `div(5760, 1440)` is 4.

**S6.** Update "applies default rate and epoch while isolating per-world overrides". The world with no `rate:` persists `{1, 1, 15}` for `{epoch_year, rate_numerator, rate_denominator}`. The world started at `epoch_year: 250`, `rate: {3, 2}` stays `{250, 3, 2}`. After 15_000 monotonic ms the default instant is 1 and the custom instant is 22 (`floor(15_000 * 3 / 2_000)`).

**S7.** Keep the name "uses monotonic elapsed time across delayed and skipped scheduler ticks without moving backward". The clock under test uses the default rate and starts at instant 0, so compare instants to `div(total, 15_000)`, not `div(total, 1000)`, in both the suspended run and the run after the scheduler restarts. Replace `steps` with `[1, 14_999, 0, 15_000, 7_500, 7_500, 30_000, 0, 1, 45_000, 60_000]`. At `{1, 15}` those partial sums land on minutes 0, 1, 2, 3, 5, 8, and 12, so the divisor is not a single step. Move the running-clock half of "uses injected monotonic and UTC sources for running and offline calculations" here: a UTC advance alone does not move `now/1`, and a later monotonic advance does. Delete that test's offline half, which expects UTC to add game minutes.

**S8.** Keep "commits each valid admin operation atomically and returns the resulting view". Pass explicit `rate: {1, 1}` so the existing remainder sequence stays the contract, and say in a comment that this rate is not the default. At the end, stop, advance UTC past the threshold, restart, and assert the last committed instant and remainder are unchanged and the anchor moved. That restart assertion fails while offline advancement still exists. In "allows explicit backward set_time and then advances monotonically", pass explicit `rate: {1, 1}` so 100_700 ms still maps to instant 100. In "rolls back the whole state and anchor when an atomic admin commit fails", do not pass a rate. Change the line 281 expectation to `{1, false, {1, 15}, 1}` and advance 15_000 ms before the failed commits and another 15_000 ms after them. The second read is instant 2 only if the original baseline was kept; a baseline published by a rolled-back commit would read 1.

**Epoch view.** "returns game instant and structured calendar view at the configured epoch" (`world_clock_test.exs` lines 173–203) starts with only `epoch_year: 12`, advances 98_000 ms, and asserts instant 98 (lines 193, 195, and 198). At `{1, 15}` that read is 6, so Task 2 would fail it without a test edit. Pass explicit `rate: {1, 1}` on that `start_world` and comment that this rate is not the default, leaving the 98_000 ms advance and the instant-98 assertions in place.

**S9.** "surfaces unavailable storage without creating a replacement epoch" starts without a rate. Advance 15_000 ms and expect instant 1, then 500 ms more and expect `{instant, paused, rate} == {1, false, {1, 15}}`. After the failed checkpoint, the UTC advance, and a successful restore, the instant and `instant_minutes` are 0: the in-memory minute was never checkpointed, and UTC does not restore it. Epoch year stays 40. The restored row's rate is `{1, 15}`. Grep all four test files for any minute-count assertion on a world started without `rate:`. Update each one to `{1, 15}` and the 15-second minute, or pass explicit `rate: {1, 1}` with a "not the default" comment when the test is about something else. Also grep for an assertion that a UTC delta advances a restored instant. The epoch-view test above is one of those minute counts; do not stop at the `{1, 1}` rate tuple.

Run those four files. S1–S9's new policy assertions fail on current code because offline elapsed is still nonzero or the default is still `{1, 1}`, including S9's rewritten storage assertions. The explicit-rate `{1, 1}` arithmetic, the pinned epoch-view test, and the race test stay green. Failures are assertion failures, not setup errors. `mix compile` passes.

### Task 2. Freeze offline elapsed and apply the 4x default
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_calendar/lib/alchemy_calendar/world_clock/calculation.ex, apps/alchemy_calendar/lib/alchemy_calendar/world_clock/worker.ex, apps/alchemy_calendar/lib/alchemy_calendar/world_clock.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9

Change `validate_opts/1` so the omitted rate is `{1, 15}`. Do not edit the `@moduledoc` or the `start_world/3` `@doc` in this task.

Change `offline_elapsed/3` so the elapsed element is always `0`, with the classification rules in Decisions. Update its `@doc` and `@spec` wording so they no longer say a forward interval is folded. Do not change `advance/4` or `fold/2`.

In `report_utc_jump/2`, keep the telemetry event, measurements, and metadata. Change the warning so neither direction says offline time was applied. Leave the `Worker` `@moduledoc` for Task 3. Leave `restore/2` calling `offline_elapsed/3`, `fold/2`, and `write/5`, so `anchor_utc` still updates after commit and the new monotonic baseline is still published only then.

Do not edit tests. Re-run the four files from Task 1 and `apps/alchemy_calendar/test/world_clock_race_test.exs`. S1–S9 pass, and the race test stays green. `mix compile` passes.

### Task 3. Document the freeze and the 4x default
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 2
**Files:** apps/alchemy_calendar/README.md, apps/alchemy_calendar/lib/alchemy_calendar/world_clock.ex, apps/alchemy_calendar/lib/alchemy_calendar/world_clock/worker.ex, apps/alchemy_calendar/lib/alchemy_calendar/world_clock/supervisor.ex
**Covers:** S10

Documentation only. Do not change behavior, and do not revert Task 2's `validate_opts/1` default or the warning text.

In `WorldClock`, correct the moduledoc and the `start_world/3` `@doc`: running time is monotonic, restart resumes from the last persisted instant and remainder, and the default rate is `{1, 15}`. In `Worker`, correct the moduledoc so restore folds no offline time, re-anchors to the observed UTC, and reports unusual jumps. In `Supervisor`, change the `:utc_now` option line so it describes UTC anchors and jump classification.

In the README, change the options list and the create example so `{1, 1}` is not the default. State that the default is `{1, 15}`, 4× real time, one 24×60 game day per 6 real hours, still overridden per world with `rate:`. Rewrite "Time, restart, and offline behavior": game time does not advance while the node is down; restart resumes from the last checkpoint; progress since that checkpoint is not recovered from UTC; `anchor_utc` moves to the observed UTC; backward jumps and forward jumps above `:large_forward_utc_seconds` are still reported and do not advance game time, including while paused. Delete the sentence that says progress since the last checkpoint is recovered from UTC. Keep the telemetry event name, metadata, `delta_seconds` truncation, and the 1000 ms checkpoint description.

Run `mix test` from the umbrella root. S9 is that suite passing. S10 is a manual read of the README section against this task.
