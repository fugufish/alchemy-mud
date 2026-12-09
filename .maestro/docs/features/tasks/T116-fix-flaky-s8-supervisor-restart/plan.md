# Plan: Fix flaky S8 supervisor restart observation
**Status:** Draft
**Task:** T116 Fix flaky S8 in AlchemyCore.PluginSupervisorCrashTest (#116)
**PRD:** GitHub issue #116@382fbb5 (task brief; no separate PRD)
**User-visible:** no — this changes only test observation and stress tooling

## Global constraints

Source of truth: approved `qa-plan.md` at `c533337`, including AC1–AC4, S1–S7, and its risk areas. No architecture or UX document exists. No seed data, accounts, flags, stubs, reset procedure, migration, or product service change is needed. Use the existing worktree and its assigned service ports. Change no product code. Keep S8's four kills and all four assertions (`down`, `children`, `listener_alive`, `tcp_connect`) unchanged.

**Verified project facts.** S8 calls `TestPluginStartup.observe_web_supervisor_crash/1` in an isolated `:peer` with `times: 4`. The helper currently monitors each killed pid and waits for `:DOWN`, but `await_replacement/3` returns as soon as `Process.whereis/1` sees a different pid; the next loop iteration reads the name afresh and crashes if that read is `nil`. One monotonic 5 second deadline covers every kill and replacement wait. `PluginWorkerSupervisor` uses `max_restarts: 3, max_seconds: 5`, and S8's peer call has a 15 second timeout. These are code facts; the QA plan's claim that contention widens this race is a hypothesis to test.

**Direction.** Keep the existing test support boundary. For each kill, resolve the current named supervisor, require a live pid distinct from the previously killed pid, monitor it, verify that it is still the current live registration immediately before `Process.exit/2`, and retry resolution if it changed or disappeared. Wait for that exact pid's `:DOWN` before seeking its replacement; accept a replacement only when its pid is distinct, live, and still registered. Use a fresh, load-tolerant bounded deadline for each kill/replacement cycle with a specific timeout diagnostic. Do not use a fixed sleep, a larger shared deadline alone, or a one-time replacement read. A liveness check and the eventual kill cannot be atomic against an unrelated concurrent death; if the target dies in that narrow interval, its monitored `:DOWN` must be handled and the helper must resolve a fresh current pid instead of counting an unissued kill. This last behavior is an implementation assumption to verify in review and stress runs.

The four effective kills must still exhaust the real supervisor's three-restart budget within its five-second OTP restart window. Track elapsed time from the first effective kill as an assertion/diagnostic of that invariant, separate from each wait deadline; never extend the product restart window or declare success by observing a different cause of subtree shutdown. If load makes four effective kills in that window impossible, fail with an explicit diagnostic and investigate rather than loosen S8. Keep the peer's 15 second call timeout in mind when choosing the per-cycle bound; change it only if measurement shows the test transport needs more time without weakening the five-second restart invariant.

Rejected: a `Process.sleep/1` between reads, only increasing the shared 5 second timeout, trusting the first non-nil replacement forever, changing the supervisor's restart settings, or reducing the number of kills. Each either leaves the race open or weakens AC2/AC3.

## Waves

Two sequential waves. Task 1 supplies a repeatable S8-only stress command and records baseline results, which may be green because the reported failure is intermittent. Task 2 changes only the test helper and runs the focused checks. S3 and S7 are full-suite verification after the fix, not separate implementation tasks. The controller's QA gate runs the approved plan's counts; acquire a Maestro lease for heavy commands.

### Task 1. Add an S8 stress harness and record the baseline
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** bin/test-s8-stress (new)
**Covers:** S1, S2, S3, S6, S7; supplies the automated commands and AC1 baseline

Add a small executable command that selects only the named S8 test, then repeats it at least 100 times in normal scheduling and at least 100 times with `elixir --erl "+S 2:2" -S mix test` (or an equivalent constrained-scheduler invocation). Keep its selection stable if test line numbers move: use ExUnit's exact test-name filter where supported, otherwise resolve the line from the test name and fail if the match is missing or ambiguous. Report completed iterations and first failure, preserving the failing exit code and output. Document the exact commands for S3's 20 contended full-suite runs, S6's single whole-file run, and S7's single clean full-suite run alongside the harness, so these automated scenarios can be run after Task 2. Run the S1/S2 modes before Task 2 and record commands, counts, elapsed time, and either reported failure shape in the task note. A green baseline is valid evidence of an intermittent race, not proof that the helper is sound. Do not alter S8 or other tests to make the baseline red.

### Task 2. Make supervisor replacement observation live and per-kill bounded
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** Task 1
**Files:** apps/alchemy_core/test/support/plugin_startup.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7

Refactor `observe_web_supervisor_crash/1` and its private replacement helper in that file only. Monitor the old target before killing it and confirm its `:DOWN`. For each later kill, resolve a new named pid distinct from the killed one, monitor it, re-resolve the name and verify identity and liveness immediately before targeting it; demonitor and retry a changed or missing registration. A replacement that dies before use is not counted as a kill. Do not allow `nil` or a stale pid to reach `Process.exit/2` or a `true = is_pid(pid)` assertion. Bound each cycle independently, sized for contended peer startup, and report which kill and observation timed out. Preserve the restart-window invariant and all returned observation fields. Update the helper's stale docstring describing the shared deadline.

Review the diff against `382fbb5` for S4/S5: every counted kill targets the current live registration, and S8's existing assertions and four-kill count are untouched. Run the Task 1 harness in both modes and the whole `PluginSupervisorCrashTest` file for S6. Record counts and failures. Then run S3's 20 full-suite iterations under `--max-cases 32` and S7's clean `mix test` once, subject to the QA plan's tracked-unrelated-failure rule; any S8 failure fails the scenario. Use leases for heavy runs and the worktree-assigned ports. Review the final diff with the `reviewer` role and have QA run the full suite once on the cheapest cloud tier before PR creation.

## Risks

- S8 is inherently timing-sensitive because the production restart budget is five seconds. A generous per-cycle wait does not guarantee budget exhaustion; explicit elapsed-time evidence and unchanged assertions are required.
- `Process.whereis/1` plus `Process.alive?/1` is still a snapshot. Review and stress must check the monitored-death path between validation and kill, and prevent counting an already dead target.
- Repeating real `:peer` startup is costly. Preserve the QA plan's minimum counts while recording duration and using the worktree's assigned ports.
- Full-suite failures unrelated to S8 need live issue-tracker confirmation before exclusion, as required by the approved QA plan.

## Unresolved

None requiring a controller decision. The exact per-cycle timeout and ExUnit selection syntax should be established by implementation measurements without changing the five-second restart-budget invariant.
