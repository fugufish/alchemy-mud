# Plan: Flaky test — TickScheduler crash isolation (killed route worker)
**Status:** Approved
**Task:** T71 Flaky test (#71)
**PRD:** GitHub issue #71@07b36a1

## Global constraints

Source of truth: `qa-plan.md`, approved at `b5b7b03` (AC1–AC3, S1–S5). There is no PRD, architecture or UX document. S1, S2, S3 and S5 are automated; S4 is a manual code read. None is user-facing, so no seed data, accounts, flags or sign-off files are needed.

**Scope.** A production fix in `AlchemyCore.EventBus.route_pid/1` (`apps/alchemy_core/lib/alchemy_core/event_bus.ex`), plus one new deterministic regression test file.

Out of scope:
- any edit to `apps/alchemy_core/test/tick_scheduler_crash_isolation_test.exs` other than Task 1's **additive** S4 assertions. No existing line in that file, assertion or timeout, may change or be removed;
- `AlchemyCore.EventBus.Route`, `AlchemyCore.TickScheduler`, `TickScheduler.SystemSubscription` and the documented "a failed or timed-out tick is not retried" contract;
- entity routes (`call({:entity, id}, …)` / `cast({:entity, id}, …)`), which use `EntitySupervisor.whereis/1`, not `route_pid/1`;
- longer timeouts, sleeps, or filtering of the `:tick_telemetry` flood (QA risk areas).

### Verified root cause

The QA plan's hypothesis is correct. Checked on this worktree at `b5b7b03` and against Elixir 1.20.5 / OTP 29 (the project toolchain):

- `route_pid/1` (`event_bus.ex:315-320`) trusts `Route.whereis/1`, a bare `Registry.lookup/2` (`event_bus/route.ex:34-40`). It starts a new worker only when the lookup returns `nil`.
- `Registry.lookup/2` reads ETS directly and does **not** check liveness. A dead pid's entry is removed only when the Registry partition process handles the linked `{:EXIT, pid, _}`. That happens asynchronously and in no order relative to the dispatching caller's own call monitor.
- So after tick 2's handler runs `Process.exit(self(), :kill)`, the scheduler can see `{:error, {:route_down, :killed}}`, mark the killer idle, and dispatch tick 3 before the partition has cleaned up. `route_pid/1` returns the dead pid, `GenServer.call/3` exits `{:noproc, _}`, `call/3` (`event_bus.ex:270-279`) maps that to `{:error, {:route_down, :noproc}}`, and the scheduler drops tick 3 by design. The test's `assert_receive {:tick, ^killer, 3, _}, 5_000` then times out.
- `emit/1` → `cast/2` has the same defect, but it fails silently: `GenServer.cast/2` to the stale pid is lost.
- Elixir's unique `Registry.register/3` (`register_key(:unique, …)`) already handles this case. If the existing entry's pid is not alive, it deletes the stale entry and registers the new pid. So `DynamicSupervisor.start_child/2` with the `:via` name succeeds even while the stale entry is still present.

**Experiment** (standalone `elixir` script in `$TMPDIR`, not committed; the worktree has no `_build` and is read-only for this run). It uses a unique `Registry`, a `DynamicSupervisor` and a `restart: :temporary` GenServer registered `:via` the Registry, which is the same shape as `Route`:
- In 20 000 unloaded iterations of "kill the worker from inside `handle_call`, then look it up right after the caller sees `:killed`", `Registry.lookup/2` returned the dead pid **1 790 times (~9 %)**. In the real test, `await_completion` and the healthy system's dispatch sit between tick 2 and tick 3, so the window is usually closed by then. Merge-queue load widens it.
- With the partition process frozen by `:sys.suspend/1`:
  1. the lookup returns the dead pid (`Process.alive?/1` is `false`);
  2. `GenServer.call/3` to it exits `{:noproc, _}`;
  3. `DynamicSupervisor.start_child/2` returns `{:ok, new_pid}`, and the lookup then returns `new_pid`;
  4. after `:sys.resume/1` the partition processes the old `:EXIT`, and the entry stays `new_pid` (cleanup deletes by `{key, {old_pid, _}}` object match).

This makes a deterministic regression test possible: suspend the `AlchemyCore.Registry` partition, kill the route, then dispatch.

### Decision: `route_pid/1` treats a dead registered pid as absent

```elixir
defp route_pid(route) do
  case Route.whereis(route) do
    nil -> start_route(route)
    pid -> if Process.alive?(pid), do: {:ok, pid}, else: start_route(route)
  end
end
```

Route workers are always local (`AlchemyCore.Registry` is a local unique registry), so `Process.alive?/1` is valid and cheap. `start_route/1` is unchanged:
- with a stale entry present it gets `{:ok, pid}`, because `register_key` replaces dead entries;
- if another caller won the race it gets `{:error, {:already_started, pid}}`, which already maps to `{:ok, pid}`;
- while the bus restarts it gets `{:error, {:route_down, _}}`, so the existing `tick_scheduler_bus_restart_test.exs` behaviour is preserved.

The fix applies to both `call/3` and `cast/2`, because both go through `route_pid/1`. The killed route on tick 2 is dead before the scheduler sees tick 2's result (the caller's monitor fired). So the check is deterministic for the failing test and does not depend on timing. There is no loop and no retry, so the change cannot mask a real failure: a route that dies *during* a call is still `{:error, {:route_down, reason}}`.

Rejected:
- **Retry once on `{:noproc, _}` in `call/3`.** This covers the same case and also a death between the lookup and the call, but it adds a second, recursive code path that no test can force deterministically. A `:noproc` after a live check means the route died concurrently, which is the same as dying mid-call, and the existing contract reports that as `route_down`. It also does not fix `cast/2`, where a lost cast gives no `:noproc`.
- **Use `GenServer.whereis(Route.via(route))`** (Registry's `whereis_name/2` checks liveness). It is equivalent, but it changes `Route.whereis/1` semantics for `stop_route/1` and any other callers. The local check in `route_pid/1` is narrower.
- **Test-only fix** (wait for the old Route's Registry entry to clear before tick 3). The race is a production defect that can drop any system's tick or any `emit/1` after a route dies. Fixing only the test would hide it.
- **Longer timeouts or sleeps.** Excluded by the QA risk areas.

### Invariants

- At most one `start_route/1` per `route_pid/1` call; no loops.
- A live registered route is used as before. Ordinary dispatch adds only one `Process.alive?/1` check.
- `{:error, {:route_down, reason}}` is still returned for a route that dies during a call, or one that cannot be started.
- In `tick_scheduler_crash_isolation_test.exs` "S6 a system that kills its route worker is isolated too", every existing line, assertion and timeout stays unchanged. Task 1 only adds lines, so that the test covers every guarantee S4 lists (S4).

### Commands and setup

From the umbrella root, with `DB_PORT` read from `.env.worktree` (the test helper calls `Alchemy.TestSupport.setup_database!/1`). Take a Maestro `suite` lease before S3 and S5, and a `file` lease before S1 and S2.

## Waves

1. Task 1 writes the deterministic regression test, which fails on current code, adds the missing S4 assertions to the flaky test, and records the S1/S2/S3/S5 baseline.
2. Task 2 applies the `route_pid/1` fix and runs every scenario green.

### Task 1. Write the stale-registry regression test, add the S4 assertions, and record the baseline
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/event_bus_stale_route_test.exs, apps/alchemy_core/test/tick_scheduler_crash_isolation_test.exs
**Covers:** S1, S2, S3, S4, S5

Create `apps/alchemy_core/test/event_bus_stale_route_test.exs` (`use ExUnit.Case, async: false`). It forces the stale-registry window deterministically:

1. Find the `AlchemyCore.Registry` partition pid: `for {_, p, _, _} <- Supervisor.which_children(AlchemyCore.Registry), is_pid(p), do: p`. Assert exactly one, because the registry is started with the default single partition (`registries.ex:13`).
2. Subscribe a sync runtime handler (unique id and topic via `AlchemyCore.EventBusHelpers.unique/1`) that sends `{:handled, n}` to the test pid. Unsubscribe in `on_exit`.
3. Dispatch event 1 and assert `{:ok, _, [_]}`. Capture `old = Route.whereis({:topic, topic})`.
4. `:sys.suspend(partition)` inside `try … after :sys.resume(partition)`, so a failing assertion can never leave the app-wide registry frozen for later tests.
5. Kill `old` and wait for its `:DOWN` via a monitor. Assert `Route.whereis({:topic, topic}) == old`; this precondition proves the window is open.
6. **Test A (`dispatch/2`):** assert `{:ok, _event, [_]} = EventBus.dispatch(event 2)` and `assert_received {:handled, 2}`. Assert `Route.whereis({:topic, topic})` is a live pid other than `old`.
7. **Test B (`emit/1`):** the same setup through `emit/1`. Assert `{:ok, _}` and `assert_receive {:handled, 2}, 1_000`.
8. After `:sys.resume(partition)`, call `:sys.get_state(partition)` as a barrier. It is a synchronous system message, so it returns only after the partition has handled every message queued ahead of it, including the old pid's `:EXIT`. Only then assert `Route.whereis({:topic, topic})` is still the new pid, so the late cleanup did not remove it. Then dispatch event 3 and assert it succeeds through that same pid. Without the barrier the assertion could pass merely because the cleanup has not run yet.

**S4 assertions (additive only).** In `tick_scheduler_crash_isolation_test.exs`, in "S6 a system that kills its route worker is isolated too", two S4 guarantees are not asserted today: "the healthy system never fails" and "exactly one killer failure, for tick 2". Immediately after the existing `assert_receive {:tick_telemetry, _pid, @failed, %{count: 1}, %{system_id: ^killer, tick_number: 2}}`, and before the existing `assert Process.alive?(scheduler)`, insert:

```elixir
refute_received {:tick_telemetry, _pid, @failed, _, %{system_id: ^healthy}}
assert Sched.drain_system_events(@failed, killer) == []
```

This mirrors the sibling test "S6 a raising system …". `drain_system_events/2` (`test/support/tick_clock.ex:303`) collects only already-delivered events, with `after 0`. Every tick has already been through `await_completion`, so all failure telemetry for ticks 1–5 is in the mailbox by then. Change nothing else in the file: no existing assertion, timeout, loop bound or helper call. `git diff` on that file must show only `+` lines. The additions pass on current code whenever the race is not hit, and they must stay green after Task 2.

On current code, Test A fails with `{:error, {:route_down, :noproc}}` and Test B fails on the missing `{:handled, 2}`. Confirm both fail for exactly those reasons.

Baseline, recorded in the task note (do not fix anything):
- S1: `mix test apps/alchemy_core/test/tick_scheduler_crash_isolation_test.exs --repeat-until-failure 500 --max-failures 1`;
- S2: `elixir --erl "+S 2:2" -S mix test apps/alchemy_core/test/tick_scheduler_crash_isolation_test.exs --repeat-until-failure 200 --max-failures 1`;
- S3: `mix test --max-cases 32 --repeat-until-failure 20 --max-failures 1`;
- S5: `mix test`.

Record the pass or fail count of each. A green baseline is expected and acceptable for S1–S3, because the race is load-dependent. The new file is the deterministic red. S5 is expected to fail only on the new file.

### Task 2. Treat a dead registered route pid as absent in `route_pid/1`
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** Task 1
**Files:** apps/alchemy_core/lib/alchemy_core/event_bus.ex
**Covers:** S1, S2, S3, S4, S5

Apply the decision exactly: change `route_pid/1` as shown and add a one-line comment saying that `Registry.lookup/2` can return a dead pid until the partition handles its `:EXIT`. In the `emit/1` `@doc`, the sentence "A cast to a worker that dies before handling it is lost" stays true. Do not add a retry, and do not touch `call/3`, `cast/2`, `start_route/1` or `Route`.

Verify, in order:
1. `apps/alchemy_core/test/event_bus_stale_route_test.exs` passes.
2. S1 and S2 pass at the stated counts with zero failures.
3. S3: 20 full-suite repetitions with zero failures.
4. S5: `mix test` exits `0`.
5. S4: `git diff 07b36a1 -- apps/alchemy_core/test/tick_scheduler_crash_isolation_test.exs` shows additions only. It must contain exactly Task 1's `refute_received` and `drain_system_events` lines and no `-` lines. Re-read the test and confirm it asserts every S4 guarantee:
   - exactly one killer `[:system, :failed]`, with `tick_number: 2`;
   - no healthy failure;
   - the scheduler stays alive;
   - killer ticks 3–5 are received.

Record each command's result in the task note.

## Risks

- **A suspended Registry partition in a test affects the whole app.** `Registry.register/3` and `lookup/2` do not call the partition, so other registrations keep working while it is suspended, and queued `:EXIT`s are processed on resume. The `try … after` resume, the `:sys.get_state/1` barrier after it, and `async: false` are mandatory.
- **Stale-dead check, not a liveness guarantee.** A route can still die between the check and the call. That is reported as `route_down`, as before; it is a genuine mid-dispatch failure, not this bug.
- **Flakiness is load-dependent.** S1–S3 raise confidence; the deterministic regression test is the proof that the specific window is closed. If #71 recurs after this lands, re-open rather than assume a new cause (QA risk areas).

## Unresolved

None.
