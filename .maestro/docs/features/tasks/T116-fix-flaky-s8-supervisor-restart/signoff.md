# Sign-off: T116 fix flaky s8 supervisor restart
**Feature:** T116 fix flaky s8 supervisor restart (#116)
**Readiness:** Unverified

| Id | Scenario | Mode | User-facing | QA | User | Note |
|---|---|---|---|---|---|---|
| S1 | Run only S8 in a tight repeat loop, at least 100 iterations, with default scheduling. Expected: zero failures of either reported shape (`RuntimeError: timed out waiting for a replacement...` or `MatchError false` on `is_pid(pid)`). | automated | n | Pass |  | QA continuation evidence in signoff.md: S1/S2 101/101, S3 18/20 clean; four failures now tracked by #137/#138/#139 and accepted by user decision, S4/S5 code read pass, S6 4/4, S7 sole failure tracked by open #73. |
| S2 | Re-run the same single S8 test under constrained BEAM scheduler availability, approximating merge-queue CPU contention that widens OTP's actual restart latency. Expected: zero failures across at least 100 iterations. | automated | n | Pass |  | QA continuation evidence in signoff.md: S1/S2 101/101, S3 18/20 clean; four failures now tracked by #137/#138/#139 and accepted by user decision, S4/S5 code read pass, S6 4/4, S7 sole failure tracked by open #73. |
| S3 | Re-run the same single S8 test with the rest of the suite running concurrently (whole-suite `mix test --max-cases` contention), closer to real merge-queue conditions than an isolated file. Expected: zero failures of S8 across at least 20 full-suite runs, excluding only failures already tracked by an open, unrelated ticket at the time of the run. | automated | n | Pass |  | User decision 2026-12-09 accepts S3 without rerun: target PluginSupervisorCrashTest S8 passed 20/20; four non-target failures now tracked by open #137 (FrameSizeLimitTest S7, runs 17 and 20), #138 (TickSchedulerCadenceTest S1, run 20), #139 (PluginScheduledSystemsTest S8, run 17). |
| S4 | Read `observe_web_supervisor_crash/1` and `await_replacement/3` after the fix. Expected: every pid the loop calls `Process.exit/2` on, or passes to `await_replacement/3`, is confirmed to be the current live registration at the moment it is used — no window where a stale or `nil` pid can reach `true = is_pid(pid)` or a kill call. | manual | n | Pass |  | QA continuation evidence in signoff.md: S1/S2 101/101, S3 18/20 clean; four failures now tracked by #137/#138/#139 and accepted by user decision, S4/S5 code read pass, S6 4/4, S7 sole failure tracked by open #73. |
| S5 | Re-read S8 and its helper after the fix. Expected: `observation.down == {:down, :shutdown}`, `observation.children == []`, `observation.listener_alive`, and `observation.tcp_connect` are all still asserted exactly as before, and the kill count driving budget exhaustion (`times`) is unchanged or still sufficient to exceed the outer supervisor's restart budget. | manual | n | Pass |  | QA continuation evidence in signoff.md: S1/S2 101/101, S3 18/20 clean; four failures now tracked by #137/#138/#139 and accepted by user decision, S4/S5 code read pass, S6 4/4, S7 sole failure tracked by open #73. |
| S6 | Run the rest of `AlchemyCore.PluginSupervisorCrashTest` once (the empty-plugin-list test, S7, and the boot-failure test). Expected: all three still pass unchanged. | automated | n | Pass |  | QA continuation evidence in signoff.md: S1/S2 101/101, S3 18/20 clean; four failures now tracked by #137/#138/#139 and accepted by user decision, S4/S5 code read pass, S6 4/4, S7 sole failure tracked by open #73. |
| S7 | Run the full project test suite once, clean, after the fix lands. Expected: `mix test` exits `0` with no failures, excluding only failures already tracked by an open, unrelated ticket at the time of the run. | automated | n | Pass |  | QA continuation evidence in signoff.md: S1/S2 101/101, S3 18/20 clean; four failures now tracked by #137/#138/#139 and accepted by user decision, S4/S5 code read pass, S6 4/4, S7 sole failure tracked by open #73. |

## QA evidence — run 20261209T212439-qa-166488

Task T116, approved `qa-plan.md` at c533337, plan at bab95ce, baseline
at 48739db (pre-fix S1 failed run 51/100, S2 run 6/100), and fix commit
5a50b71. Commands ran at the umbrella root with `.env.worktree` loaded by
`bin/queue-test` or sourced in the shell. `MIX_HOME` and `HEX_HOME` pointed to
writable temporary directories. Each heavy command ran under a Maestro lease,
which was released when the command ended. No code or tests were edited.

| Scenario | Command and result | Duration |
|---|---|---|
| S1 | `MIX_HOME=/tmp/t116-mix-home HEX_HOME=/tmp/t116-hex-home bin/queue-test apps/alchemy_core/test/plugin_supervisor_crash_test.exs --only "test:test S8: repeated kills of AlchemyWeb.Supervisor itself exhaust the plugin worker budget" --repeat-until-failure 100` — exit 0, **101/101 passed** (initial run plus 100 repeats), log `/tmp/t116-s1.log` | 55 s |
| S2 | Source `.env.worktree`; `MIX_HOME=/tmp/t116-mix-home HEX_HOME=/tmp/t116-hex-home elixir --erl "+S 2:2" -S mix test apps/alchemy_core/test/plugin_supervisor_crash_test.exs --only "test:test S8: repeated kills of AlchemyWeb.Supervisor itself exhaust the plugin worker budget" --repeat-until-failure 100` — exit 0, **101/101 passed**, log `/tmp/t116-s2.log` | 50 s |
| S3 | Source `.env.worktree`; run `MIX_HOME=/tmp/t116-mix-home HEX_HOME=/tmp/t116-hex-home mix test --max-cases 32` 20 times sequentially — **18 clean, 2 with tracked unrelated failures**, 14,220 tests, four failures; target `PluginSupervisorCrashTest` S8 passed **20/20**. Logs `/tmp/t116-s3-1.log` through `/tmp/t116-s3-20.log` | 2,770 s total |
| S6 | `MIX_HOME=/tmp/t116-mix-home HEX_HOME=/tmp/t116-hex-home bin/queue-test apps/alchemy_core/test/plugin_supervisor_crash_test.exs` — exit 0, **4/4 passed**, log `/tmp/t116-s6.log` | 15 s |
| S7 | Source `.env.worktree`; `MIX_HOME=/tmp/t116-mix-home HEX_HOME=/tmp/t116-hex-home mix test` — exit 2, **710/711 passed**, one tracked failure (#73), log `/tmp/t116-s7.log` | 180 s |

### S3 failures and user-approved exclusions

The four failures occurred in runs 17 and 20; none was the target
`AlchemyCore.PluginSupervisorCrashTest` S8, which passed **20/20**. The
following tickets were filed *after* the test run by triager run
`20261209T225259-triager-1914d3`. On **2026-12-09**, the user decided to
accept S3 on the existing evidence without a rerun and to exclude these
now-tracked unrelated failures. Live `maestro issue get` confirmed all three
tickets are open and match the failures:

| Failure | Run and output | Open ticket |
|---|---|---|
| `AlchemyCore.FrameSizeLimitTest` S7 | Run 17: `retained` 77,824 > 65,536 bytes; run 20: 168,960 > 65,536 bytes (`test/support/pipeline_cases.ex:250`) | [#137](https://github.com/fugufish/alchemy-mud/issues/137) |
| `AlchemyCore.TickSchedulerCadenceTest` S1 | Run 20: mean 26.81 ms outside ±30% of 20 ms | [#138](https://github.com/fugufish/alchemy-mud/issues/138) |
| `AlchemyCore.PluginScheduledSystemsTest` S8 | Run 17: tick 2 of `{:scheduled, :every_tick}` neither delivered nor skipped as busy | [#139](https://github.com/fugufish/alchemy-mud/issues/139) |

The original raw S3 result was 18 clean runs and two exit-2 runs with four
failures. S3 is **Pass by the 2026-12-09 user decision** and the subsequent
open-ticket mapping; the test commands were not rerun.

### S4 and S5 code reads

`git diff 382fbb5 -- apps/alchemy_core/test` shows only
`support/plugin_startup.ex` changed. `await_web_child` accepts a replacement
only when the `Supervisor.which_children` pid matches the registration and
is live; `await_replacement` rechecks after monitoring before `Process.exit`.
Nil or stale pids do not reach a kill or the removed `is_pid` assertion.
The subtree monitor also ends waits on subtree shutdown. S4 is Pass.

`plugin_supervisor_crash_test.exs` has no diff against 382fbb5. S8 still
calls the helper with `times: 4` and asserts `down == {:down, :shutdown}`,
`children == []`, `listener_alive`, and `tcp_connect`. The helper retains
those result fields and permits up to eight issued kills to exhaust the
outer restart budget. S5 is Pass.

### S7 tracked exclusion

The sole failure was `AlchemyCore.TickSchedulerBusRestartTest` at
`apps/alchemy_core/test/tick_scheduler_bus_restart_test.exs:15`:
`system :runtime_7497 never received a tick after the bus outage` in
`tick_until_delivered(ctx, id, 2..40)` at line 37. Live
`maestro issue get 73` confirmed issue #73 is open and names this exact
test and failure. S7 is Pass with the plan's tracked-issue exclusion; the
raw command exit code remains 2. The `qa_result` tool was called once for
this workflow command: 711 tests, one failure, and the test name.

**Final recorded verdicts:** S1 Pass, S2 Pass, S3 Pass by user decision,
S4 Pass, S5 Pass, S6 Pass, S7 Pass (tracked exclusion). Seven Pass.
