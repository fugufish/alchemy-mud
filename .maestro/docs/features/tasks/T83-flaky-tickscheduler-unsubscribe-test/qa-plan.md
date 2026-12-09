# QA Plan: Flaky TickScheduler unsubscribe test can exhaust virtual tick budget during reconciliation
**Status:** Approved
**Task:** T83 Flaky TickScheduler unsubscribe test (#83)
**PRD:** GitHub issue #83@382fbb5

## Root cause recap

`AlchemyCore.TickSchedulerUnsubscribeTest` "a stale reservation cannot
activate the id's new owner, and its late install is reconciled away"
(`apps/alchemy_core/test/tick_scheduler_unsubscribe_test.exs:18`) drives the
scheduler on `AlchemyCore.TestTickClock`, a virtual clock
(`apps/alchemy_core/test/support/tick_clock.ex:1-137`). `Sched.tick/1`
(`tick_clock.ex:221-224`) only waits for the scheduler to re-arm its next
cadence timer (`TestTickClock.await_armed/3`); it does **not** wait for a
reconcile `Task`
(`apps/alchemy_core/lib/alchemy_core/tick_scheduler.ex:840-870`) started by
that tick to finish. The test's own `tick_until_delivered/5`
(`tick_scheduler_unsubscribe_test.exs:296-319`) pumps a *bounded* range of
virtual ticks (`1..30` at line 46) hoping delivery lands inside that budget,
treating every `:reconciling` skip in between as a no-op. When the scheduler
starts two reconciles back to back — late `complete_reservation` then a
stale `cancel_system` setting `reconcile_again` — and reconciliation is slow
because the shared, suite-wide `AlchemyCore.EventBus.Subscriptions`
GenServer (`apps/alchemy_core/lib/alchemy_core/event_bus/subscriptions.ex`)
is contended, the helper can exhaust its 30-tick budget on synchronous
`:reconciling` skips before the real tick finally lands, and
`:stale_owned_N never reached {:b, :stale_owned_N}` flunks.

Today there is no telemetry event or public query for "reconcile finished"
— the scheduler only tracks it internally as `bus: :ready | :reconciling`
state (`tick_scheduler.ex:338`), unexposed outside `:sys.get_state/1`. The
suggested fix (issue #83) is to wait for reconciliation to finish — via a
new telemetry event or an exposed `:ready` query — before pumping ticks,
rather than relying on a fixed virtual-tick budget. `tick_until_delivered/5`
has three call sites in this file (lines 46, 125, 200); the "reconcile from
an older membership" test (line 82, using the helper at line 125) and the
"caller that dies mid-removal" test (line 173, using the helper at line
200) share the identical bounded-budget-over-`:reconciling` pattern and are
equally exposed to this race, so a fix must cover the shared helper, not
just the call site named in the issue.

Issue #73 (bus restart / overrun recovery flakes) is suspected to share this
same root cause: a fixed virtual-tick budget or a flat per-iteration receive
window racing an async reconcile/cleanup task, rather than synchronizing on
its completion. Two more local helpers show the same shape —
`tick_until_delivered/3` in
`apps/alchemy_core/test/tick_scheduler_bus_restart_test.exs:122-136` (bounded
range `2..40` at line 37, driven via `Sched.tick_outcome/3`, treating
`{:skipped, :reconciling}` as a no-op while `Subscriptions` restarts) and
`tick_until_resumed/3` in
`apps/alchemy_core/test/tick_scheduler_overrun_test.exs:275-302` (bounded
ranges `2..20` at line 197 and `5..25` at line 260, with a flat
`after 5_000 -> flunk(...)` per iteration, treating `{:skipped,
:cleanup_pending}` as a no-op while a route-teardown cleanup task runs). If
the same completion-synchronization mechanism adopted for AC1 applies to
these two helpers as well, the three previously-flaky tests in this family
should be fixed by the same change and can close #73 alongside #83.

## Scenarios

| Id | Scenario | Source | Mode | User-facing | Test |
|---|---|---|---|---|---|
| S1 | Read the fixed `tick_until_delivered/5` (or its replacement) and confirm it no longer treats a fixed virtual-tick range as the mechanism for awaiting reconciliation — it must synchronize on an explicit, deterministic reconcile-completion signal (a telemetry event, an exposed `:ready`/state query, or equivalent), not merely a larger or retried range. Expected: no code path where reconciliation taking "too long" relative to a tick count can cause the helper to give up while reconciliation is still legitimately in progress. | AC1 | manual | n | n/a — code read of `apps/alchemy_core/test/tick_scheduler_unsubscribe_test.exs` and any touched files in `apps/alchemy_core/lib/alchemy_core/tick_scheduler.ex` / `apps/alchemy_core/test/support/tick_clock.ex`, diffed against `382fbb5`. |
| S2 | Run only the previously-flaky test in a tight repeat loop. Expected: zero failures across every repetition, with the test still reaching `{:b, id}` and never `{:a, id}`. | AC1 | automated | n | `apps/alchemy_core/test/tick_scheduler_unsubscribe_test.exs:18` — `mix test apps/alchemy_core/test/tick_scheduler_unsubscribe_test.exs:18 --repeat-until-failure 500 --max-failures 1`, run from the umbrella root. |
| S3 | Re-run the same single test under constrained BEAM scheduler availability, approximating full-suite contention on the shared `AlchemyCore.EventBus.Subscriptions` process. Expected: zero failures; the fix must not merely be "harder to hit," it must close the race. | AC1 | automated | n | `apps/alchemy_core/test/tick_scheduler_unsubscribe_test.exs:18` — `elixir --erl "+S 2:2" -S mix test apps/alchemy_core/test/tick_scheduler_unsubscribe_test.exs:18 --repeat-until-failure 200 --max-failures 1`. |
| S4 | Read the fixed test and confirm it still asserts every original guarantee named in the issue: the stale reservation's `complete_reservation` and `cancel_system` calls still return `{:error, :stale_reservation}` / `{:error, :stale_reservation, :owned}`; `bus_config(namespace, id)` still shows B's config winning after A's late install briefly overwrites it; the scheduler still reconciles the id back to B; and A's handler (`{:a, id}`) still never receives a tick (`refute_received`). Expected: all assertions present and unweakened — no assertion deleted, no check turned into logging-only, no widened tolerance that would let `{:a, id}` slip through undetected. | AC2 | manual | n | n/a — code read of `tick_scheduler_unsubscribe_test.exs:18-55`, diffed against `382fbb5`. |
| S5 | Read the other two call sites of the shared helper — "a reconcile from an older membership is rerun..." (`tick_scheduler_unsubscribe_test.exs:82`, helper call at line 125) and "a caller that dies mid-removal releases the id..." (line 173, helper call at line 200) — and confirm they use the same fixed, repaired synchronization as S1/S2, not a leftover bounded-range wait. Expected: no remaining call site still depends on a fixed virtual-tick count to observe reconcile completion. | AC3 | manual | n | n/a — code read of `tick_scheduler_unsubscribe_test.exs:82-128` and `:173-203`, diffed against `382fbb5`. |
| S6 | Run those two sibling tests in a tight repeat loop each. Expected: zero failures across every repetition. | AC3 | automated | n | `apps/alchemy_core/test/tick_scheduler_unsubscribe_test.exs` — `mix test apps/alchemy_core/test/tick_scheduler_unsubscribe_test.exs:82 --repeat-until-failure 300 --max-failures 1` and `mix test apps/alchemy_core/test/tick_scheduler_unsubscribe_test.exs:173 --repeat-until-failure 300 --max-failures 1`. |
| S7 | Run the whole `tick_scheduler_unsubscribe_test.exs` file repeatedly under full-suite-style parallel load (other test modules running concurrently), approximating the merge-queue retest conditions that originally surfaced the 1/20 failure. Expected: zero failures in this file across all runs. | AC4 | automated | n | 20 separate full-suite invocations of `mix test --max-cases 32` from the umbrella root, tallying only failures in `tick_scheduler_unsubscribe_test.exs`: `failures=0; for run in $(seq 1 20); do mix test --max-cases 32; rc=$?; if [ "$rc" -ne 0 ]; then failures=$((failures + 1)); printf 'run %s failed (exit %s)\n' "$run" "$rc"; fi; done; printf 'failed runs: %s/20\n' "$failures"` — a failure is only chargeable to this AC if it names `tick_scheduler_unsubscribe_test.exs`; failures in unrelated already-tracked flaky tests (e.g. #79 `connection_lifecycle_test.exs:6`, #58 `notifier_poll_fallback_test.exs:11`) do not count against this scenario. |
| S8 | Run the full project test suite once, clean, after the fix lands. Expected: `mix test` exits `0` with no failures anywhere in the suite. | AC5 | automated | n | Whole suite — `mix test`, run from the umbrella root. |
| S9 | Read `tick_until_delivered/3` (`tick_scheduler_bus_restart_test.exs:122-136`) and `tick_until_resumed/3` (`tick_scheduler_overrun_test.exs:275-302`) after the fix and confirm each one either (a) now synchronizes on the same deterministic recovery/reconcile-completion signal used for AC1, with no remaining fixed virtual-tick range or flat per-iteration `after 5_000` as its only bound, or (b) is explicitly left unchanged with a documented reason the AC1 mechanism does not apply to it and a follow-up ticket filed for #73's remaining scope. Expected: no helper left silently depending on a tick-count/timeout race while claiming to be fixed. | AC6 | manual | n | n/a — code read of `tick_scheduler_bus_restart_test.exs:122-136` and `tick_scheduler_overrun_test.exs:275-302`, diffed against `382fbb5`. |
| S10 | Run "runtime systems are re-subscribed after EventBus.Subscriptions restarts" across 501 total runs in fresh VMs, 3 runs per VM (under the restart-intensity limit — see Risk areas). Expected: zero failures across every run. | AC6 | automated | n | `apps/alchemy_core/test/tick_scheduler_bus_restart_test.exs:15` — `failures=0; for i in $(seq 1 167); do mix test apps/alchemy_core/test/tick_scheduler_bus_restart_test.exs:15 --repeat-until-failure 2 --max-failures 1; rc=$?; if [ "$rc" -ne 0 ]; then failures=$((failures + 1)); printf 'vm %s failed (exit %s)\n' "$i" "$rc"; fi; done; printf 'failed vms: %s/167\n' "$failures"`, run from the umbrella root (167 VMs × 3 runs = 501 runs; a failure is any non-zero exit). |
| S11 | Re-run the same bus-restart test under constrained BEAM scheduler availability, across 201 total runs in fresh VMs, 3 runs per VM. Expected: zero failures across every run. | AC6 | automated | n | `apps/alchemy_core/test/tick_scheduler_bus_restart_test.exs:15` — `failures=0; for i in $(seq 1 67); do elixir --erl "+S 2:2" -S mix test apps/alchemy_core/test/tick_scheduler_bus_restart_test.exs:15 --repeat-until-failure 2 --max-failures 1; rc=$?; if [ "$rc" -ne 0 ]; then failures=$((failures + 1)); printf 'vm %s failed (exit %s)\n' "$i" "$rc"; fi; done; printf 'failed vms: %s/67\n' "$failures"` (67 VMs × 3 runs = 201 runs; a failure is any non-zero exit). |
| S12 | Run "an abnormal dispatch task exit cleans up the route before the system resumes" in a tight repeat loop. Expected: zero failures across every repetition. | AC6 | automated | n | `apps/alchemy_core/test/tick_scheduler_overrun_test.exs:171` — `mix test apps/alchemy_core/test/tick_scheduler_overrun_test.exs:171 --repeat-until-failure 500 --max-failures 1`, run from the umbrella root. |
| S13 | Re-run the same dispatch-task-exit test under constrained BEAM scheduler availability. Expected: zero failures. | AC6 | automated | n | `apps/alchemy_core/test/tick_scheduler_overrun_test.exs:171` — `elixir --erl "+S 2:2" -S mix test apps/alchemy_core/test/tick_scheduler_overrun_test.exs:171 --repeat-until-failure 200 --max-failures 1`. |
| S14 | Run "a failed route teardown keeps the system busy until a retried cleanup succeeds" in a tight repeat loop. Expected: zero failures across every repetition. | AC6 | automated | n | `apps/alchemy_core/test/tick_scheduler_overrun_test.exs:206` — `mix test apps/alchemy_core/test/tick_scheduler_overrun_test.exs:206 --repeat-until-failure 500 --max-failures 1`, run from the umbrella root. |
| S15 | Re-run the same failed-teardown test under constrained BEAM scheduler availability. Expected: zero failures. | AC6 | automated | n | `apps/alchemy_core/test/tick_scheduler_overrun_test.exs:206` — `elixir --erl "+S 2:2" -S mix test apps/alchemy_core/test/tick_scheduler_overrun_test.exs:206 --repeat-until-failure 200 --max-failures 1`. |
| S16 | Run `tick_scheduler_bus_restart_test.exs` and `tick_scheduler_overrun_test.exs` repeatedly under full-suite-style parallel load, approximating merge-queue retest conditions. Expected: zero failures in either file across all runs. | AC6 | automated | n | 20 separate full-suite invocations of `mix test --max-cases 32` from the umbrella root, tallying only failures in `tick_scheduler_bus_restart_test.exs` or `tick_scheduler_overrun_test.exs`: `failures=0; for run in $(seq 1 20); do mix test --max-cases 32; rc=$?; if [ "$rc" -ne 0 ]; then failures=$((failures + 1)); printf 'run %s failed (exit %s)\n' "$run" "$rc"; fi; done; printf 'failed runs: %s/20\n' "$failures"` — a failure is only chargeable to this AC if it names one of those two files; other already-tracked flaky tests (e.g. #79, #58) do not count against this scenario. |

## Risk areas

- **A fix that adds production telemetry/state exposure touches shared
  scheduler code.** If the dev adds a new telemetry event or a public
  `:ready` query to `tick_scheduler.ex` to let tests synchronize on reconcile
  completion, that is new surface on code every scheduled system depends on;
  S7/S8 (full-suite runs) are there specifically to catch any regression in
  ordinary (non-test) scheduler behavior introduced by that change.
- **Over-waiting can mask a real stuck-reconcile bug.** A fix that makes the
  helper wait indefinitely (or for a very long real-time timeout) for
  reconcile completion, with no bound at all, would hide a genuine
  reconciliation hang as a slow-but-passing test instead of a failure. The
  replacement synchronization should still time out and flunk clearly if
  reconciliation never actually completes — S1 should confirm a bound still
  exists, just not a virtual-tick-count bound.
- **The three call sites of the shared helper must all get the same fix.**
  Patching only the test named in the issue (line 46) while leaving lines
  125 and 200 on the old bounded-range pattern would leave two equally
  flaky, untracked races in place; S5/S6 exist specifically to catch a
  partial fix.
- **This test is unrelated to the separate `route_pid/1` investigation from
  T71.** T71's QA plan (`.maestro/docs/features/tasks/T71-flaky-test/qa-plan.md`)
  already found this test's reconcile path never calls `EventBus.route_pid/1`
  and passes in isolation with and without that unrelated fix — so a
  `route_pid/1`-shaped fix here would be the wrong fix entirely; confirm the
  actual change targets the tick-budget/reconcile-synchronization gap
  described above, not EventBus routing.
- **Flakiness is inherently load-dependent.** S2/S3/S6/S7/S10-S16 at
  hundreds of repetitions raise confidence but cannot *prove* the race is
  gone; if CI reports any of these tests flaky again after the fix, re-open
  rather than assume a new, unrelated cause.
- **#73's tests may need a different mechanism and should not be forced.**
  `tick_until_delivered/3` in `tick_scheduler_bus_restart_test.exs` and
  `tick_until_resumed/3` in `tick_scheduler_overrun_test.exs` watch for
  different conditions (`Subscriptions` restart reconciliation vs. route
  cleanup/teardown) than the unsubscribe test's helper, so the exact
  completion signal each needs to wait on may differ. If the AC1 mechanism
  does not fit one or both cleanly, split that work back out under #73
  rather than widening this fix to force a match — S9 is the checkpoint for
  that decision.
- **Keep any production-code change minimal.** This task's scope is test
  timing, not scheduler behavior. If a new telemetry event or `:ready`
  query is needed to synchronize the #73 tests too, it should reuse the
  same signal added for AC1 rather than adding a second, bespoke one —
  watch for an unnecessarily large diff to `tick_scheduler.ex` as a sign the
  fix has outgrown "test timing."
- **S10/S11 cannot run as plain in-VM `--repeat-until-failure` loops — this
  is a restart-intensity artifact, not a test or fix defect.** The bus-restart
  test (`tick_scheduler_bus_restart_test.exs:15`) kills
  `AlchemyCore.EventBus.Subscriptions` once per run. `AlchemyCore.EventBus`
  is `:rest_for_one` with the default 3-restarts-in-5s intensity limit
  (`event_bus.ex:135`), supervised itself under the `:one_for_one`
  `AlchemyCore.Supervisor` (`application.ex:22`) at the same default limit.
  In a single VM, repeating this test with `--repeat-until-failure N`
  exhausts that limit and shuts the application down at exactly run 16,
  observed every time on both the unfixed and fixed code — it is unrelated
  to the race this task is fixing. A single full-suite run only kills
  `Subscriptions` twice, so S8 and S16 are unaffected. S10/S11 instead run
  the test in short bursts (`--repeat-until-failure 2`, i.e. 3 runs per VM,
  under the limit) across many fresh VMs via an outer shell loop, so each
  VM's restart budget resets before the next batch.
