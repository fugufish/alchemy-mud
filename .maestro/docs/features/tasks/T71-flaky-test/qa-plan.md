# QA Plan: Flaky test — TickScheduler crash isolation (killed route worker)
**Status:** Approved
**Task:** T71 Flaky test (#71)
**PRD:** GitHub issue #71@07b36a1

## Root cause hypothesis

`apps/alchemy_core/test/tick_scheduler_crash_isolation_test.exs:51` ("S6 a
system that kills its route worker is isolated too") drives the scheduler
through a `TestTickClock` virtual clock, so the scheduler's own tick cadence
and the test's `assert_receive`/`await_completion` synchronization are
deterministic. What is **not** virtualized is the `killer` system's bus
route: `AlchemyCore.EventBus.Route` is a real OTP `GenServer`, registered in
`AlchemyCore.Registry` and supervised `restart: :temporary` under
`AlchemyCore.EventBus.RouteSupervisor`.

When the killer's handler calls `Process.exit(self(), :kill)` on tick 2, it
kills the Route process from inside its own `handle_call({:dispatch, _},
...)`. The dispatch task's `GenServer.call/3` has its own monitor on that
call and observes the exit immediately, so `AlchemyCore.EventBus.dispatch/2`
returns `{:error, {:route_down, :killed}}` right away; the scheduler
processes that as a normal failed dispatch, emits `[:system, :failed]` for
tick 2, and marks the killer system `:idle` again
(`apps/alchemy_core/lib/alchemy_core/tick_scheduler.ex:676-728`). All of that
is synchronous with `await_completion/3`, so the scheduler side is not racy.

`AlchemyCore.Registry`'s removal of the dead Route pid is a **second,
independent** monitor, owned by the Registry's own process, and its `:DOWN`
handling is not ordered against the dispatch task's monitor. `route_pid/1`
(`apps/alchemy_core/lib/alchemy_core/event_bus.ex`) resolves the route via
`Route.whereis/1` (a plain `Registry.lookup/2`) and only starts a new child
when that lookup returns `nil`; it never retries when `GenServer.call/3`
hits the stale, already-dead pid. So there is a genuine (if normally very
narrow) window in which: the scheduler already believes the killer is idle
and dispatches tick 3, `Route.whereis/1` still returns the pid that was
`:kill`ed on tick 2, `GenServer.call/3` to that dead pid raises `:exit,
{:noproc, _}` immediately, and `dispatch/3`
(`apps/alchemy_core/lib/alchemy_core/tick_scheduler/system_subscription.ex:204-223`)
reports that as a plain `{:error, {:route_down, :noproc}}` — a failed tick,
which by design (`@moduledoc` of `tick_scheduler.ex`: "a failed or timed-out
tick is not retried") is **not** retried. Tick 3 is silently dropped and
never redelivered, so `assert_receive {:tick, ^killer, 3, _}` in the test
waits the full 5 s and times out. Meanwhile the real, application-registered
`AlchemyCore.TickScheduler` (started by the app on a real clock, exercised
by the third test in the same file) keeps emitting `:tick_telemetry` to the
shared test mailbox the whole time the test is blocked, which is consistent
with the "100+ messages, tick numbers around 1631" noted in the issue — a
side effect of the stall, not its cause. Under merge-queue load the
scheduling window between the Route's death and the Registry's cleanup
widens enough to be hit; under a quiet CI run it almost never is.

This reads as a **real production race** (`route_pid/1` trusts a
`Registry.lookup/2` result that can be stale for a dead process), not merely
an artifact of the test's synchronization. AC2 is written so the fix can
land either way: if dev fixes `route_pid/1`/`call/3` to recover from
`:noproc` (e.g. retry `start_route/1` once), the existing test should pass
unmodified at a much higher iteration count; if dev instead judges this
acceptable per the documented "not retried" contract and adjusts the test to
tolerate (not loosen) that by synchronizing on the Route's actual death
before advancing to tick 3, the scenarios below exercise that path too.

## Scenarios

| Id | Scenario | Source | Mode | User-facing | Test |
|---|---|---|---|---|---|
| S1 | Run only the previously-flaky test in a tight repeat loop with randomized scheduling (`--seed` left to vary run over run). Expected: zero failures across every repetition — tick 3/4/5 are always delivered to the killer after its route is killed on tick 2, with no `assert_receive` timeout. | AC1 | automated | n | `apps/alchemy_core/test/tick_scheduler_crash_isolation_test.exs` — `mix test apps/alchemy_core/test/tick_scheduler_crash_isolation_test.exs --repeat-until-failure 500 --max-failures 1`, run from the umbrella root. |
| S2 | Re-run the same single test under constrained BEAM scheduler availability, to approximate the CPU contention a merge-queue retest sees (narrows the OTP scheduler's chance to run before the next tick's dispatch). Expected: zero failures; no reliance on real sleeps or timeouts being "long enough" under contention. | AC2 | automated | n | `apps/alchemy_core/test/tick_scheduler_crash_isolation_test.exs` — `elixir --erl "+S 2:2" -S mix test apps/alchemy_core/test/tick_scheduler_crash_isolation_test.exs --repeat-until-failure 200 --max-failures 1`. |
| S3 | Re-run the same single test with many unrelated test modules competing for schedulers at once, closer to the actual merge-queue retest conditions (whole-suite `mix test` contention rather than an isolated file). Expected: zero failures, except failures solely in these known-unrelated flaky tests, each tracked by an open ticket: `AlchemyCore.ConnectionLifecycleTest` at `connection_lifecycle_test.exs:6` (#79); `AlchemyCore.NotifierPollFallbackTest` at `notifier_poll_fallback_test.exs:11` (#58); `AlchemyCore.TickSchedulerUnsubscribeTest` at `tick_scheduler_unsubscribe_test.exs:18` (#83). This one was shown unrelated to the `route_pid/1` change: its reconcile path never calls `route_pid/1`, and it passes in isolation with and without the fix (investigation run 20261208T221234-dev-71d141). Any other failure fails S3, including any failure of `tick_scheduler_crash_isolation_test.exs` or `event_bus_stale_route_test.exs`. | AC2 | automated | n | `apps/alchemy_core/test/tick_scheduler_crash_isolation_test.exs` plus the rest of the suite — run 20 separate full-suite invocations of `mix test --max-cases 32` from the umbrella root, tallying failures per run: `failures=0; for run in $(seq 1 20); do mix test --max-cases 32; rc=$?; if [ "$rc" -ne 0 ]; then failures=$((failures + 1)); printf 'run %s failed (exit %s)\n' "$run" "$rc"; fi; done; printf 'failed runs: %s/20\n' "$failures"`. |
| S4 | Re-read the fixed test and confirm it still asserts every original guarantee: tick 2's telemetry reports exactly one `[:system, :failed]` for the killer with `tick_number: 2`; the healthy system never appears in a `[:system, :failed]` event; the scheduler process stays alive throughout; and the killer keeps receiving ticks 3, 4 and 5 after its route is recreated. Expected: all five assertions are present and unweakened (no widened timeout used to paper over a real drop, no assertion deleted or turned into a soft/`Unverified`-style check). | AC2 | manual | n | n/a — code read of `apps/alchemy_core/test/tick_scheduler_crash_isolation_test.exs`, diffed against the version at `07b36a1`. |
| S5 | Run the full project test suite once, clean, after the fix lands. Expected: `mix test` exits `0` with no failures anywhere in the suite, including the other `tick_scheduler_*_test.exs` files and the `event_bus_*_test.exs` files that share `AlchemyCore.EventBus.Route`/`AlchemyCore.Registry`. | AC3 | automated | n | Whole suite — `mix test`, run from the umbrella root. |

## Risk areas

- **The fix could be a sleep/longer-timeout in disguise.** Raising
  `await_completion`'s timeout, or inserting a `Process.sleep/1` before tick
  3, would make the test pass more often without closing the race; it would
  still fail occasionally under enough load, and `--repeat-until-failure`
  with scheduler contention (S2/S3) is the main defense against that kind of
  fix being accepted.
- **A test-only fix must still prove the system guarantee, not just hide the
  timing.** If the dev's fix is in the test (e.g. polling for the Route's
  actual death/recreation before advancing to tick 3) rather than in
  `route_pid/1`, S4 must confirm it still asserts that the killer resumes
  receiving ticks — a test that merely stops asserting tick 3 (e.g. skips to
  checking tick 5 only) would silently violate AC2's "keep what it asserts."
- **`await_completion` only proves the *scheduler's* phase is idle, not that
  the Route/Registry state has settled.** Any fix that leans on
  `await_completion` alone to order tick 3 is addressing the wrong
  synchronization point per the root-cause hypothesis above; watch for this
  specifically when reviewing a test-only fix.
- **A `route_pid/1` fix changes shared, heavily-used code.** `AlchemyCore.EventBus`
  backs every scheduled system and every plugin event handler, not just the
  tick scheduler; S5 (full suite) and S3 (whole-suite contention) are there
  specifically to catch a regression in ordinary (non-killed) route dispatch
  introduced by a retry-on-`:noproc` change — for example, a retry that masks
  a genuinely-gone route and returns success when it should report a failure,
  or one that loops instead of bounding itself to a single retry.
- **The "1631 ticks" mailbox flood is a symptom, not the bug.** It comes from
  the real, application-registered `AlchemyCore.TickScheduler` (exercised by
  the third test in this file on a real clock) continuing to emit telemetry
  into the shared test process mailbox while this test is blocked; it should
  disappear once tick 3 stops timing out, but a fix that merely silences or
  filters that telemetry instead of fixing the tick-3 drop would leave the
  real race in place.
- **Flakiness is inherently load-dependent.** Even S1-S3 at hundreds of
  repetitions cannot *prove* the race is gone, only raise confidence; if CI
  reports this test flaky again after the fix, re-open rather than assume a
  new, unrelated cause.
- **Known unrelated failure exception for S3:** three open tickets are
  excluded. #79 is a socket-connection monitor race in
  `AlchemyCore.ConnectionLifecycleTest`
  (`connection_lifecycle_test.exs:6`), unrelated to EventBus routes. #58
  is a Postgres notifier poll-fallback timing flake in
  `AlchemyCore.NotifierPollFallbackTest`
  (`notifier_poll_fallback_test.exs:11`); that test never calls
  `route_pid/1`. #83 is `AlchemyCore.TickSchedulerUnsubscribeTest`
  (`tick_scheduler_unsubscribe_test.exs:18`), shown unrelated to the
  `route_pid/1` change: its reconcile path never calls `route_pid/1`, and
  it passes in isolation with and without the fix (investigation run
  20261208T221234-dev-71d141). Any other failure fails S3, including any
  failure of `tick_scheduler_crash_isolation_test.exs` or
  `event_bus_stale_route_test.exs`.
