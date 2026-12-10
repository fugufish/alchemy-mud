# Plan: Flaky TickScheduler unsubscribe test — wait for reconcile/cleanup instead of a tick budget
**Status:** Approved
**Task:** T83 Flaky TickScheduler unsubscribe test (#83)
**PRD:** GitHub issue #83@742c202

## Global constraints

Source of truth: `qa-plan.md`, approved at `742c202` (AC1–AC6, S1–S16). It also covers #73. There is no PRD, architecture or UX document. S2, S3, S6, S7, S8 and S10–S16 are automated. S1, S4, S5 and S9 are manual code reads. Nothing is user-facing, so no seed data, accounts, flags or sign-off files are needed.

**Scope.** Test timing only. **No production code changes.** `apps/alchemy_core/lib/**` must have an empty diff against `742c202`.

Out of scope:
- `AlchemyCore.TickScheduler`, `SystemSubscription`, `EventBus.Subscriptions` and their telemetry;
- widening any tick range, adding `Process.sleep/1` before ticks, or raising `after` timeouts as the fix (QA S1/S9);
- weakening, deleting or loosening any existing assertion (QA S4). This includes `assert reason == :reconciling` / `:cleanup_pending`, `refute_received` of the stale tag, and the `{:a, id}` / `{:old, id}` checks;
- the `route_pid/1` area from T71 (QA risk areas).

### Verified root cause

Checked on this worktree at `742c202`:

- `Sched.tick/1` (`test/support/tick_clock.ex`, `TickSchedulerHelpers.tick/1`) advances the virtual clock and waits only for the scheduler to re-arm its cadence timer. It does not wait for any task the scheduler started.
- Reconciliation runs in a task under `DispatchSupervisor` (`tick_scheduler.ex` `start_reconcile/1`). While it is in flight, `state.bus_retry == {:task, ref, generation}` and `state.bus == :reconciling`, so every eligible tick of a runtime system is skipped as `:reconciling` (`skip_reason/2`). The skip happens synchronously inside the scheduler's wakeup. A virtual tick costs microseconds of real time, so the tests' bounded pumps (`1..30`, `3..40`, `2..40`) can be used up in a few milliseconds while one real-time reconcile is blocked on a contended, suite-wide `Subscriptions` process. That gives `never reached {:b, id}` (#83) and `never received a tick after the bus outage` (#73, bus restart).
- A route cleanup also runs in a task: phase `{:cleaning, work}`, which skips as `:cleanup_pending`. Before it starts, a killed dispatch stays in phase `{:dispatching, work}` until the scheduler handles the task's `:DOWN`, and a tick in that window skips as `:busy`. `tick_until_resumed/3` (overrun test) has two weaknesses:
  - It waits for cleanup by monitoring the task pids from `Sched.dispatch_tasks/1`. That shows the task died, not that the **scheduler** has consumed its result and `:DOWN`. Erlang gives no ordering between the task→scheduler signal and the test→clock→scheduler timer message.
  - On tick 2 of `:171`, the dead dispatch may not have been handled yet, so it gets `:busy` and `assert reason == :cleanup_pending` fails.

  This is the same race: a pump that does not wait for scheduler-side task completion.
- `reconciled/3` clears the slot and starts a rerun in one callback when the generation fence fires (`reconcile_again` or a changed generation). `task_down/4` → `start_cleanup/3` / `complete/4` likewise moves a phase in one callback. So a read between callbacks never sees a false "settled" state in the middle of a hand-off.
- The scheduler has no telemetry or public query for "reconcile finished". The internal state is a plain map. Tests already read GenServer state with `:sys.get_state/1` (e.g. `tick_scheduler_exit_test.exs:93`, `notifier_poll_fallback_test.exs`).

### Decision: one test-support helper, `Sched.await_settled/3`, built on `:sys.get_state/1`

Add `await_settled(ctx, system_id, timeout \\ 5_000)` to `AlchemyCore.TickSchedulerHelpers` in `apps/alchemy_core/test/support/tick_clock.ex`. It polls `:sys.get_state(ctx.scheduler)` every ~2 ms of real time and returns `:ok` once both of these hold:

1. `state.bus_retry` is not `{:task, _ref, _generation}`, so no reconcile task is in flight; and
2. `state.systems[system_id]` is `nil` or its `phase` is neither `{:dispatching, _}` nor `{:cleaning, _}`. A dispatch or cleanup task for that system is not in flight, or its result has been consumed.

It does **not** wait on a retry *timer*: `bus_retry: {:timer, _}` or phase `{:retry, _}`. Those fire only on a virtual advance, so waiting on them would deadlock. The next `Sched.tick/1` fires them. If not settled by `timeout` (real ms), it calls `flunk/1` with `bus_retry`, `bus` and the system's phase. A hung reconcile or cleanup therefore fails clearly and is not hidden (QA risk: over-waiting).

`:sys.get_state/1` is itself a synchronous system message. Each read therefore reflects every message the scheduler handled before it, including task results and `:DOWN`s that had already arrived. The internal field names (`bus_retry`, `systems`, `phase`) are tied to the test in exactly one place, this helper. They are documented in `tick_scheduler.ex` (`@typedoc phase`, `init/1` state comments). If they change, the helper fails loudly.

**Usage rule:** every bounded pump calls `Sched.await_settled(ctx, id)` immediately **before** each `Sched.tick/1` / `Sched.tick_outcome/4`. Do not call it while the system's handler is deliberately blocked on a barrier: it would wait out `{:dispatching, _}` and flunk. The existing ranges stay exactly as they are. They are now safety caps, not the synchronization mechanism. With settling, each pump needs at most about two ticks: one to fire an armed retry timer, one to deliver. The `after 5_000` per-iteration receives stay as bounds on "an outcome arrives". They are not used to wait for completion, because every skip and lag outcome is emitted synchronously in the scheduler callback that follows the settled read.

The same mechanism applies to the #73 helpers: bus restart waits on a reconcile task, and overrun waits on a dead dispatch and then a cleanup task. **#73 does not split back out.**

Rejected:
- **New telemetry event (e.g. `[:alchemy, :tick_scheduler, :bus, :reconciled]`).** It adds production surface for a test-only need. An event alone is also not enough: a failed reconcile arms a retry timer that needs a virtual tick. The test would need a "reconcile started / ended / retry armed" protocol, and one more event per system for cleanup (#73). That is a larger diff to shared scheduler code, which the QA risk areas warn against.
- **Public `bus_status/1` / `:ready` query.** This is production API for tests. Waiting for `bus == :ready` also deadlocks whenever a retry timer is armed, because the bus stays `:reconciling` until a virtual advance. It does not cover cleanup (#73).
- **Wider ranges or longer per-iteration timeouts.** These only make the flake rarer (QA S1/S9).
- **Waiting for `Sched.dispatch_tasks/1` to be empty, or monitoring those pids.** A dead task does not mean the scheduler has consumed its result and `:DOWN`. This is the existing `tick_until_resumed/3` weakness.

### Invariants

- No file under `apps/alchemy_core/lib/` changes.
- Every pump keeps its original range and every original assertion. Settling only adds waits before ticks.
- `await_settled/3` is always bounded in real time and flunks with the scheduler state it observed.
- A pending retry timer never blocks `await_settled/3`.

### Commands and setup

Run from the umbrella root. Read `DB_PORT` from `.env.worktree` (the test helper calls `Alchemy.TestSupport.setup_database!/1`). Take a Maestro `file` lease before each single-file loop (S2, S3, S6, S10–S15) and a `suite` lease before S8 and the 20-run loop. S7 and S16 use the same command, so one 20-run loop is tallied for both: failures naming `tick_scheduler_unsubscribe_test.exs` count against S7, failures naming `tick_scheduler_bus_restart_test.exs` or `tick_scheduler_overrun_test.exs` count against S16, and other already-tracked flakes (#79, #58) count against neither.

## Waves

1. Task 1 writes a deterministic regression file for the settle contract. It is red on current code because the helper does not exist. It also records the baseline for every automated scenario.
2. Task 2 adds `await_settled/3` and adopts it in `tick_scheduler_unsubscribe_test.exs` (#83).
3. Task 3 adopts it in the #73 bus-restart and overrun helpers and runs the final full-suite checks.

### Task 1. Write the settle regression tests and record the baseline
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/tick_scheduler_settle_test.exs
**Covers:** S2, S3, S6, S7, S8, S10, S11, S12, S13, S14, S15, S16

Create `apps/alchemy_core/test/tick_scheduler_settle_test.exs` (`use ExUnit.Case, async: false`, `setup` calls `Sched.attach_telemetry()`). Call the helper under test **only** as `apply(Sched, :await_settled, [ctx, id, timeout])`, following the `apply/3` convention in `TickSchedulerHelpers`, so the file compiles without warnings before the helper exists. Use `Helpers.unique/1` ids and `Helpers.on_exit_unsubscribe/1` for bus ids. Every `:sys.suspend/1` goes in `try … after :sys.resume/1` and is also covered by an `on_exit` resume guard, as `resume/1` in the unsubscribe test does, so the app-wide `Subscriptions` can never stay frozen.

Tests:

1. **"a held reconcile exhausts any tick budget, and await_settled waits it out"** (#83 shape).
   - Subscribe `id` and deliver tick 1 with `await_completion`.
   - Call `Helpers.unsubscribe_if_exported(bus_id)`, then `:sys.suspend(Subscriptions)`.
   - Tick 2: `await_completion(ctx, id, 2)` and assert the `:no_subscriber` failure. The reconcile task is now in flight and blocked.
   - Root-cause evidence, which passes on current code: pump ticks 3..32 and assert each `Sched.tick_outcome(ctx, id, n) == {:skipped, :reconciling}`. Thirty virtual ticks pass with no delivery, independent of real time. This is exactly how the 30-tick budget is exhausted.
   - The contract is called directly in the test process, with no `Task`. A spawned task would exit at once on the missing helper, so `Task.yield/2` would return an exit result, not `nil`.
     - While the reconcile is still held, `assert_raise ExUnit.AssertionError, fn -> apply(Sched, :await_settled, [ctx, id, 300]) end`. The helper must wait and then flunk on its own timeout, not return `:ok`.
     - Then `:sys.resume(Subscriptions)` and assert `apply(Sched, :await_settled, [ctx, id, 10_000]) == :ok`.
   - Finally assert `Sched.tick_outcome(ctx, id, 33) == :delivered`, on the very first tick after settling.
2. **"await_settled waits for a killed dispatch's cleanup"** (overrun `:171` shape). Use `dispatch_timeout_ms: 30_000` and a barrier-blocked handler.
   - Tick 1 and `assert_receive` it. Take `[task] = Sched.dispatch_tasks(scheduler)`, then `Process.exit(task, :kill)`.
   - Immediately `:ok = apply(Sched, :await_settled, [ctx, id, 5_000])`.
   - Assert `:sys.get_state(scheduler).systems[id].phase == :idle`. Then `Sched.tick(ctx)` and `assert_receive {:tick, ^id, 2, _}, 5_000`, and `refute_received` any `@skipped` telemetry for `id` and tick 2 (no `:busy`, no `:cleanup_pending`). Do not use `tick_outcome/4` here, because the handler blocks on the barrier. Release the barrier and `await_completion(ctx, id, 2)`.
3. **"await_settled does not wait on a cleanup retry timer"** (overrun `:206` shape).
   - Same setup, but unregister `AlchemyCore.EventBus.RouteSupervisor` before killing the task. Copy `hide_route_supervisor/0` / `restore_route_supervisor/1` from `tick_scheduler_overrun_test.exs`.
   - `:ok = apply(Sched, :await_settled, [ctx, id, 5_000])` must return. Assert the phase matches `{:retry, _}`.
   - Restore the supervisor. Tick 2 → `{:skipped, :cleanup_pending}`. Settle. `Sched.tick(ctx)` and `assert_receive {:tick, ^id, 3, _}, 5_000` (not `tick_outcome/4`, since the handler blocks). Release the barrier and `await_completion(ctx, id, 3)`.
4. **"await_settled covers a Subscriptions restart"** (bus restart `:15` shape).
   - Subscribe `id` and deliver tick 1. Kill `Subscriptions` and wait for its `:DOWN`.
   - Poll until a new pid is registered (copy `await_registered/3`).
   - A new registered pid does not prove that the scheduler has handled the old pid's `:DOWN`. Until it does, it still looks `:ready`, and tick 2 could fail with `:no_subscriber`. So also poll `:sys.get_state(scheduler).bus_pid != old`, bounded to 5 s with a 2 ms sleep and a `flunk/1` on timeout. The `:DOWN` handler sets `bus_pid` to `nil`, and a later successful reconcile sets it to the new pid, so this condition holds exactly once the `:DOWN` has been consumed and the bus is `:reconciling` or already re-reconciled. From then on, a runtime tick can only skip as `:reconciling` or be delivered.
   - Then for `n <- 2..3`: settle, then `tick_outcome`. Assert a `:delivered` occurs by tick 3 at the latest: at most one tick to fire an armed retry timer, then delivery. Every non-delivery must be `{:skipped, :reconciling}`.
   - Assert `bus_id in sync_ids`.

On current code, tests 1–4 must each fail **only** with `UndefinedFunctionError` for `AlchemyCore.TickSchedulerHelpers.await_settled/3`, raised in the test process at the first `apply/3` call to it.
- In test 1, that call is inside `assert_raise ExUnit.AssertionError`. The error is a different exception, so `assert_raise` reports it ("expected ExUnit.AssertionError … got UndefinedFunctionError"), and it comes after the 30 `:reconciling` assertions have passed.
- In test 4, it comes after the `bus_pid` poll has passed. Confirm this from the output, and confirm no test leaves `Subscriptions` suspended or the route supervisor unregistered (the next file in the run must pass).

**Honesty note.** The original flakes are load-dependent and cannot be made red deterministically through the existing tests unchanged. The failing-first evidence is in two parts:
- test 1's deterministic reproduction that a held reconcile uses up a 30-tick pump;
- red-on-missing-helper checks that pin the settle contract (waits for in-flight reconcile and cleanup tasks, and does not wait on timers).

Baseline, recorded in the task note (do not fix anything). Record the pass and fail counts for each:
- S2: `mix test apps/alchemy_core/test/tick_scheduler_unsubscribe_test.exs:18 --repeat-until-failure 500 --max-failures 1`;
- S3: `elixir --erl "+S 2:2" -S mix test apps/alchemy_core/test/tick_scheduler_unsubscribe_test.exs:18 --repeat-until-failure 200 --max-failures 1`;
- S6: the same file at `:82` and `:173`, `--repeat-until-failure 300` each;
- S10/S11: `tick_scheduler_bus_restart_test.exs:15` at 500 and at `+S 2:2` 200;
- S12/S13: `tick_scheduler_overrun_test.exs:171` at 500 and at `+S 2:2` 200;
- S14/S15: `tick_scheduler_overrun_test.exs:206` at 500 and at `+S 2:2` 200;
- S7/S16: the shared 20-run `mix test --max-cases 32` loop from `qa-plan.md`, tallied per file;
- S8: `mix test`.

A green baseline for the load-dependent loops is expected and acceptable. S8 and the 20-run loop are expected to fail only on the new file, plus any already-tracked unrelated flakes, which must be named.

### Task 2. Add `await_settled/3` and use it in the unsubscribe test's pump
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** Task 1
**Files:** apps/alchemy_core/test/support/tick_clock.ex, apps/alchemy_core/test/tick_scheduler_unsubscribe_test.exs
**Covers:** S2, S3, S6, S7, S8

1. In `AlchemyCore.TickSchedulerHelpers` (`test/support/tick_clock.ex`), add `await_settled(ctx, system_id, timeout \\ 5_000)`:
   - implement exactly the Decision: a `:sys.get_state/1` poll of `bus_retry` and `systems[system_id].phase`, ~2 ms sleep, a real-time deadline from `System.monotonic_time(:millisecond)`, and `flunk/1` reporting `bus_retry`, `bus` and the phase;
   - write a `@doc` stating what it waits for, that it never waits on retry timers, and the usage rule (not while a handler is barrier-blocked).

   Change no other helper.
2. In `tick_scheduler_unsubscribe_test.exs`, in `tick_until_delivered/5`, add `Sched.await_settled(ctx, id)` as the first statement of each iteration, before `Sched.tick(ctx)`. Update the helper comment to say that it settles scheduler-side reconcile and cleanup work before each tick and that the range is a safety cap. Change nothing else:
   - the three call sites (`:46`, `:125`, `:200`) and their ranges stay;
   - every assertion stays.

   `git diff 742c202 -- apps/alchemy_core/test/tick_scheduler_unsubscribe_test.exs` must show only the added call and the comment edit.

Verify, in order:
1. `apps/alchemy_core/test/tick_scheduler_settle_test.exs` passes, all four tests.
2. S2 (500) and S3 (`+S 2:2`, 200) with zero failures.
3. S6: `:82` and `:173` at 300 each, zero failures.
4. S8: `mix test` exits `0`, apart from #73's still-unfixed files only if one of them flakes; name it.
5. S7: the 20-run loop with zero failures charged to `tick_scheduler_unsubscribe_test.exs`.
6. `git diff 742c202 --stat -- apps/alchemy_core/lib` is empty.

Record each result in the task note.

### Task 3. Settle before each tick in the #73 bus-restart and overrun pumps
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** Task 2
**Files:** apps/alchemy_core/test/tick_scheduler_bus_restart_test.exs, apps/alchemy_core/test/tick_scheduler_overrun_test.exs
**Covers:** S8, S10, S11, S12, S13, S14, S15, S16

1. `tick_scheduler_bus_restart_test.exs`, `tick_until_delivered/3`: call `Sched.await_settled(ctx, id)` before each `Sched.tick_outcome(ctx, id, n)`. Keep the ranges `2..40` / `3..40` and the `assert reason == :reconciling`. Update the comment.
2. `tick_scheduler_overrun_test.exs`, `tick_until_resumed/3`: call `Sched.await_settled(ctx, id)` before each `Sched.tick(ctx)`. Remove the `for task <- tasks` monitor-and-`assert_receive {:DOWN, …}` block and its comment, because settling replaces it with a stronger, scheduler-side wait. Keep:
   - `assert reason == :cleanup_pending`;
   - `assert length(tasks) <= 1`;
   - the `TestTickClock.pending` bound;
   - the ranges `2..20` / `5..25`.

   Update the helper comment. Leave the `2..4` `tick_outcome` loop in the `:206` test untouched: it deliberately ticks against a hidden supervisor and asserts `:cleanup_pending`.

Verify, in order:
1. The settle regression file still passes.
2. S10/S11, S12/S13, S14/S15 at their stated counts with zero failures.
3. S8: `mix test` exits `0`.
4. S16 (and a re-tally of S7): the 20-run loop with zero failures charged to the three target files.
5. `git diff 742c202 --stat -- apps/alchemy_core/lib` is empty.
6. For S9, `git diff 742c202` of both files shows only the added settle calls, the removed task-`:DOWN` wait, and comment edits.

Record each result in the task note.

## Risks

- **Coupling to internal state.** `await_settled/3` reads `bus_retry`, `systems` and `phase` through `:sys.get_state/1`. A scheduler refactor that renames them breaks the helper loudly: it raises or flunks, it does not pass silently. The coupling is confined to one function.
- **Settling while a handler is blocked deadlocks to a flunk.** The usage rule forbids it. All current call sites settle only before ticks whose delivery has not happened yet.
- **Killing or suspending app-wide processes in the new test file** (`Subscriptions`, the route supervisor) can affect later files. The file is `async: false`, and every suspension and unregistration is undone in `after` / `on_exit`, mirroring the existing tests.
- **Flakiness is load-dependent.** The repeat loops raise confidence. The settle contract tests are the deterministic proof. If #83 or #73 recurs, re-open them rather than assume a new cause (QA risk areas).

## Unresolved

None.
