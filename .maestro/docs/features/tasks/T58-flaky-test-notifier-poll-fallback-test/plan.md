# Plan: Deterministic notifier poll fallback test
**Status:** Approved
**Task:** T58 flaky-test-notifier-poll-fallback-test (#58)
**PRD:** GitHub issue #58 (task brief and acceptance criteria)@07b36a1

## Global constraints

The approved `qa-plan.md` at `2a29ec2` defines automated scenarios S1–S4. There is no separate PRD, architecture, or UX document for this task. This is a backend test fix, so no user-visible behavior, setup assets, accounts, flags, migrations, stubs, or new services are needed. The existing test PostgreSQL service and `NotifierCase` fixtures suffice. Do not change production code or tests outside the fallback test unless the test-only approach proves insufficient.

**Verified facts:** `Poller.init/1` sends an immediate `:tick`; `handle_info(:tick)` calls `drain(state, true)` and schedules the next tick relative to that handling. `:wake` only enqueues `:drain`; handling `:drain` calls `drain(state, false)`. `Listener.pause/1` sets `paused`, closes its notification connection, and calls `Poller.sync/1`; while paused, `:connect` is ignored and the former subscription cannot send a new wake. The listener can have sent a wake before pause, so its sync call does not alone prove all worker work is finished. `Notifier.child(notifier, :poller)` exposes the test instance's poller PID; `NotifierCase` starts an isolated notifier and cleans the queue before and after the case.

**Decision:** Fix timing in `notifier_poll_fallback_test.exs` only. Set `poll_interval_ms` well beyond the entire test (for example 120_000 ms). After `await_listening` and `pause_listener`, establish poller quiescence *before enqueue*: use `Poller.sync/1` to get past any listener wake already sent, then a bounded test helper that reads the private `:sys.get_state(poller).busy` and exits only when `MapSet.size(busy) == 0`. Give that helper a deadline; if it expires, `flunk` with the observed poller state. Synchronize once more if needed to account for queued drains. Reading private poller state is accepted here for a regression test. The queue is empty before enqueue, so startup worker completions cannot schedule a claimed-work drain. Enqueue the unique route, call `Poller.sync/1` to order the test after any already queued poller messages, and use a short bounded non-zero `refute_receive` window (for example 300 ms) before the explicit tick. A broken pause could still let asynchronous `NOTIFY -> Listener -> wake -> :drain -> Worker` delivery occur; that path is not ordered by `Poller.sync/1`, and a zero-timeout check would miss it. Send `:tick` directly to that poller PID and assert the matching delivery with a generous bounded timeout. This enters the same `handle_info(:tick) -> drain(state, true) -> Worker` path as a scheduled tick. Do not call `wake`, `resume`, or `:drain` to trigger delivery, because those use the non-reconcile path. The long timer and quiescence barrier mean no legitimate delivery can occur in the negative window, so it cannot race a periodic tick. Keep the listener paused through the positive assertion and verify the delivered route and message identity. Optionally assert `:sys.get_state(Notifier.child(notifier, :listener)).paused` after pausing.

**Assumption to test:** The quiescence helper must reliably wait for all startup worker assignments without depending on a fixed sleep. If state inspection shows a queued drain can still start a worker after the barrier, strengthen the test-only barrier before enqueue; do not use the negative receive window to mask an incomplete barrier. The bounded non-zero negative receive is required separately to detect a broken listener pause. No new public polling API is justified while direct `send(poller, :tick)` exercises the existing periodic handler. Rejected: changing poll timer scheduling or adding a production test hook for one regression test; both widen behavior and API surface unnecessarily.

**Verification:** From the umbrella root with the worktree's normal test database, run `mix test apps/alchemy_core/test/notifier_poll_fallback_test.exs --repeat-until-failure 50`, all `apps/alchemy_core/test/notifier_*_test.exs`, and the full repository workflow `bin/queue-test` (or `mix test` if the workflow entry point is unavailable). Use a Maestro lease for heavy test commands. The controller's later QA run remains a separate gate. Do not hard-code a database port; use `.env.worktree` where required.

## Waves

Two sequential waves: Task 1 updates the existing test for S1–S4; Task 2 verifies S1–S4.

### Task 1. Make the poll fallback test deterministic
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/notifier_poll_fallback_test.exs
**Covers:** S1, S2, S3, S4

Replace the 4-second periodic wait with the quiescence, sync, bounded non-zero negative receive, and explicit `:tick` described above. Keep the existing isolated notifier, listener pause, unique route, receiver, and positive delivery assertion. Do not weaken the assertion that delivery occurs only after the explicit tick while reconnect remains suppressed. An existing implementation may pass the updated test immediately; record that this is a deterministic repair of a flaky test, not a production red/green change.

### Task 2. Verify the fallback test and notifier regressions
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** Task 1
**Files:** apps/alchemy_core/test/notifier_poll_fallback_test.exs
**Covers:** S1, S2, S3, S4

Confirm the explicit trigger reaches `Poller.handle_info(:tick)`, the listener stays paused through delivery, and the bounded non-zero refute precedes the trigger. Run `mix test apps/alchemy_core/test/notifier_poll_fallback_test.exs --repeat-until-failure 50`, all `apps/alchemy_core/test/notifier_*_test.exs`, then `bin/queue-test` (or `mix test` if unavailable). Investigate failures, adjust the test-only barrier if needed, and repeat affected checks. Commit the test change with the verification results.
