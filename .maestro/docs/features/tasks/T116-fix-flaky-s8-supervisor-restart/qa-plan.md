# QA Plan: Fix flaky S8 supervisor restart observation
**Status:** Approved
**Task:** T116 Fix flaky S8 supervisor restart observation in PluginSupervisorCrashTest (#116)
**PRD:** GitHub issue #116@382fbb5

## Root cause hypothesis

`AlchemyCore.PluginSupervisorCrashTest` S8
(`apps/alchemy_core/test/plugin_supervisor_crash_test.exs:49`) drives
`TestPluginStartup.observe_web_supervisor_crash/1`
(`apps/alchemy_core/test/support/plugin_startup.ex:150`), which repeatedly
kills the real `AlchemyWeb.Supervisor` process and, between kills, calls
`await_replacement/3` (`plugin_startup.ex:179`) to busy-poll
`Process.whereis/1` until a new pid distinct from the one just killed is
registered — all inside a single 5-second monotonic deadline shared across
every kill in the loop.

The issue reports two concrete failure shapes from 60 solo runs of S8
(2 failures):

- `RuntimeError: timed out waiting for a replacement AlchemyWeb.Supervisor
  after a kill` (`plugin_startup.ex:179`) — the restarted process did not
  get a new, differently-identified, registered pid before the shared
  5-second deadline expired. Under CPU contention (the same conditions a
  merge-queue retest sees), OTP's supervisor restart — spawn, init, and the
  underlying `AlchemyWeb.Endpoint`'s own re-listen on its port — can take
  longer than this helper budgets, especially on later kills in the loop
  where the deadline has already been partly consumed by earlier kills.
- `MatchError false` on `true = is_pid(pid)` (`plugin_startup.ex:142`) — the
  *next* iteration's `Process.whereis(web_supervisor)` returned `nil`
  instead of a pid. This means the previous kill's replacement had
  registered (`await_replacement/3` returned `:ok`) but then crashed, was
  killed, or otherwise unregistered again before the next iteration read
  `Process.whereis/1` — a second race on top of the first, since nothing
  between `await_replacement/3`'s success and the next kill's
  `Process.whereis/1` call fixes the pid in place.

Both shapes are the same underlying problem: the helper observes supervisor
restart state by racing live `Process.whereis/1` polls against OTP's own
async restart machinery, with no monitor on the replacement and only a
coarse, loop-wide deadline. A fix should make the wait for "a live,
correctly-identified replacement" deterministic (e.g. monitor the new pid
directly, or synchronize on a replacement-specific signal instead of a
shared clock budget) and close the window between confirming a replacement
exists and that same pid still being the one the next kill targets, rather
than only widening the deadline. AC2/AC3 below are written so either a
polling-based or monitor/telemetry-based fix can satisfy them, as long as it
does not weaken what S8 proves.

## Acceptance criteria

- **AC1** — S8 passes reliably: repeated solo runs of S8 alone (at least 100
  iterations, including under CPU load/contention) produce zero failures of
  either reported shape.
- **AC2** — The helper never kills or asserts on a nil or stale pid: the
  `MatchError false` path at `plugin_startup.ex:142` cannot occur — every
  pid the loop kills is confirmed live and is the current registration at
  the moment it is targeted.
- **AC3** — S8 still asserts the original behavior unweakened: budget
  exhaustion after repeated kills (`observation.down == {:down, :shutdown}`,
  `observation.children == []`), plus listener/TCP survival
  (`observation.listener_alive`, `observation.tcp_connect`) — no assertion
  removed, loosened, or turned into a no-op to make the flake disappear.
- **AC4** — No regression: the rest of `PluginSupervisorCrashTest` (S1/S7/the
  boot-failure test) and the full `mix test` suite stay green.

## Scenarios

| Id | Scenario | Source | Mode | User-facing | Test |
|---|---|---|---|---|---|
| S1 | Run only S8 in a tight repeat loop, at least 100 iterations, with default scheduling. Expected: zero failures of either reported shape (`RuntimeError: timed out waiting for a replacement...` or `MatchError false` on `is_pid(pid)`). | AC1 | automated | n | `apps/alchemy_core/test/plugin_supervisor_crash_test.exs` — `mix test apps/alchemy_core/test/plugin_supervisor_crash_test.exs --only test --repeat-until-failure 100 --max-failures 1` (or an equivalent `--seed`-varying loop of at least 100 runs), filtered to the S8 test name, run from the umbrella root. |
| S2 | Re-run the same single S8 test under constrained BEAM scheduler availability, approximating merge-queue CPU contention that widens OTP's actual restart latency. Expected: zero failures across at least 100 iterations. | AC1 | automated | n | `apps/alchemy_core/test/plugin_supervisor_crash_test.exs` — `elixir --erl "+S 2:2" -S mix test apps/alchemy_core/test/plugin_supervisor_crash_test.exs --repeat-until-failure 100 --max-failures 1`, filtered to the S8 test name. |
| S3 | Re-run the same single S8 test with the rest of the suite running concurrently (whole-suite `mix test --max-cases` contention), closer to real merge-queue conditions than an isolated file. Expected: zero failures of S8 across at least 20 full-suite runs, excluding only failures already tracked by an open, unrelated ticket at the time of the run. | AC1 | automated | n | Whole suite, tallied per run — `failures=0; for run in $(seq 1 20); do mix test --max-cases 32; rc=$?; if [ "$rc" -ne 0 ]; then failures=$((failures + 1)); printf 'run %s failed (exit %s)\n' "$run" "$rc"; fi; done; printf 'failed runs: %s/20\n' "$failures"`, run from the umbrella root. |
| S4 | Read `observe_web_supervisor_crash/1` and `await_replacement/3` after the fix. Expected: every pid the loop calls `Process.exit/2` on, or passes to `await_replacement/3`, is confirmed to be the current live registration at the moment it is used — no window where a stale or `nil` pid can reach `true = is_pid(pid)` or a kill call. | AC2 | manual | n | n/a — code read of `apps/alchemy_core/test/support/plugin_startup.ex`, diffed against `382fbb5`. |
| S5 | Re-read S8 and its helper after the fix. Expected: `observation.down == {:down, :shutdown}`, `observation.children == []`, `observation.listener_alive`, and `observation.tcp_connect` are all still asserted exactly as before, and the kill count driving budget exhaustion (`times`) is unchanged or still sufficient to exceed the outer supervisor's restart budget. | AC3 | manual | n | n/a — code read of `apps/alchemy_core/test/plugin_supervisor_crash_test.exs` and `plugin_startup.ex`, diffed against `382fbb5`. |
| S6 | Run the rest of `AlchemyCore.PluginSupervisorCrashTest` once (the empty-plugin-list test, S7, and the boot-failure test). Expected: all three still pass unchanged. | AC4 | automated | n | `apps/alchemy_core/test/plugin_supervisor_crash_test.exs` — `mix test apps/alchemy_core/test/plugin_supervisor_crash_test.exs`. |
| S7 | Run the full project test suite once, clean, after the fix lands. Expected: `mix test` exits `0` with no failures, excluding only failures already tracked by an open, unrelated ticket at the time of the run. | AC4 | automated | n | Whole suite — `mix test`, run from the umbrella root. |

## Risk areas

- **A deadline bump is not a fix.** Simply raising the 5-second deadline in
  `observe_web_supervisor_crash/1`/`await_replacement/3`, or inserting a
  `Process.sleep/1`, would reduce the flake rate without closing either
  race; it would still fail occasionally under enough contention. S1-S3's
  repeat counts and scheduler/suite contention are the main defense against
  that kind of fix being accepted.
- **Fixing AC1 could silently break AC2 or AC3.** A fix that, say, retries
  `Process.whereis/1` until it gets *any* pid (not necessarily the current
  live one, and not necessarily different from the one just killed) could
  make the `RuntimeError` disappear while reopening the `MatchError` window
  or changing what the loop actually proves. S4/S5's code reads exist
  specifically to catch that.
- **The helper is shared test support, not product code**, but it backs
  every `with_web_peer`/S8-style scenario in this file; a change here should
  not alter the live `AlchemyWeb.Supervisor`/`AlchemyCore.PluginSupervisor`
  restart behavior itself (`apps/alchemy_core/lib/alchemy_core/plugin_worker_supervisor.ex`,
  `plugin_supervisor.ex`) — only how the test observes it.
- **Flakiness is inherently load-dependent.** Even 100+ repetitions at S1-S2
  and 20 full-suite runs at S3 cannot *prove* the race is gone, only raise
  confidence; if this test or `PluginSupervisorCrashTest` as a whole is
  reported flaky again after the fix, re-open rather than assume a new,
  unrelated cause.
- **Known unrelated flaky tests may still be present in the suite** (for
  example the `AlchemyCore.ConnectionLifecycleTest` and
  `AlchemyCore.NotifierPollFallbackTest` races tracked in prior tickets).
  S3/S7 should exclude only failures already tracked by an open ticket at
  the time of the run, verified against the live tracker rather than this
  plan's text, and any other failure — including any failure of S8 itself —
  fails the scenario.
- **`:peer` boot cost makes repeat loops slow.** `with_web_peer/2` compiles
  and boots the real `:alchemy_web` plugin in an isolated node per test
  invocation; S1-S3's iteration counts should be chosen to stay within a
  practical CI/dev time budget while still giving the flake a realistic
  chance to reproduce.
- All scenarios are automated-preferred with code-read fallbacks for the
  two non-mechanically-checkable assertion-preservation criteria (AC2/AC3);
  none are user-facing, and this task's path is marked not user-visible, so
  `## Sign-off readiness` is intentionally omitted.
