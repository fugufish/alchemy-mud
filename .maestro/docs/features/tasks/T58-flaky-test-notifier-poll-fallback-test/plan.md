# Plan: Deterministic notifier poll fallback test
**Status:** Draft
**Task:** T58 flaky-test-notifier-poll-fallback-test (#58)
**PRD:** GitHub issue #58 (task brief and acceptance criteria)@07b36a1

## Global constraints

The approved `qa-plan.md` at `2a29ec2` defines automated scenarios S1–S4. There is no separate PRD, architecture, or UX document for this task. This is a backend test fix, so no user-visible behavior, setup assets, accounts, flags, migrations, stubs, or new services are needed. The existing test PostgreSQL service and `NotifierCase` fixtures suffice. Do not change production code or tests outside the fallback test unless the test-only approach proves insufficient.

**Verified facts:** `Poller.init/1` sends an immediate `:tick`; `handle_info(:tick)` calls `drain(state, true)` and schedules the next tick relative to that handling. `:wake` and `:drain` call `drain(state, false)`. `Listener.pause/1` sets `paused`, closes its notification connection, and calls `Poller.sync/1`; while paused, `:connect` is ignored and the former subscription cannot send a new wake. The listener can have sent a wake before pause, so its sync call does not alone prove all worker work is finished. `Notifier.child(notifier, :poller)` exposes the test instance's poller PID; `NotifierCase` starts an isolated notifier and cleans the queue before and after the case.

**Decision:** Fix timing in `notifier_poll_fallback_test.exs` only. Set `poll_interval_ms` well beyond the entire test (for example 120_000 ms). After `await_listening` and `pause_listener`, establish poller quiescence *before enqueue*: use `Poller.sync/1` to get past any listener wake already sent, then a bounded test helper that observes `:sys.get_state(poller).busy` becoming empty and synchronizes once more if necessary. The queue is empty before enqueue, so startup worker completions cannot schedule a claimed-work drain. Enqueue the unique route, call `Poller.sync/1` to order the test after any already queued poller messages, and use `refute_receive` with zero timeout to assert the receiver mailbox is empty. Send `:tick` directly to that poller PID and assert the matching delivery with a generous bounded timeout. This enters the same `handle_info(:tick) -> drain(state, true) -> Worker` path as a scheduled tick. Do not call `wake`, `resume`, or `:drain` to trigger delivery, because those use the non-reconcile path. The long timer means a periodic tick cannot race the negative assertion or delivery. Keep the listener paused through the positive assertion and verify the delivered route and message identity.

**Assumption to test:** The quiescence helper must reliably wait for all startup worker assignments without depending on a fixed sleep. If state inspection shows a queued drain can still start a worker after the barrier, strengthen the test-only barrier before enqueue; do not mask it with a wall-clock `refute_receive` window. No new public polling API is justified while direct `send(poller, :tick)` exercises the existing periodic handler. Rejected: changing poll timer scheduling or adding a production test hook for one regression test; both widen behavior and API surface unnecessarily.

**Verification:** From the umbrella root with the worktree's normal test database, run `mix test apps/alchemy_core/test/notifier_poll_fallback_test.exs --repeat-until-failure 50`, all `apps/alchemy_core/test/notifier_*_test.exs`, and the full repository workflow `bin/queue-test` (or `mix test` if the workflow entry point is unavailable). Use a Maestro lease for heavy test commands. The controller's later QA run remains a separate gate. Do not hard-code a database port; use `.env.worktree` where required.

## Waves

Two sequential waves: Task 1 updates the existing test for every automated scenario; Task 2 checks the poll path and runs stability and regression checks.

### Task 1. Make the poll fallback test deterministic
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/notifier_poll_fallback_test.exs
**Covers:** S1, S2, S3, S4

Replace the 4-second periodic wait and 300 ms negative window with the quiescence, sync, zero-timeout mailbox check, and explicit `:tick` described above. Keep the existing isolated notifier, listener pause, unique route, receiver, and positive delivery assertion. Do not weaken the assertion that delivery occurs only after the explicit tick while reconnect remains suppressed. An existing implementation may pass the updated test immediately; record that this is a deterministic repair of a flaky test, not a production red/green change.

### Task 2. Verify the poll path and regression stability
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** Task 1
**Files:** apps/alchemy_core/test/notifier_poll_fallback_test.exs
**Covers:** S1, S2, S3, S4

Review the final test to confirm the explicit trigger reaches `Poller.handle_info(:tick)` and the listener is paused before enqueue through delivery. Run the 50-repeat command, all notifier tests, then `bin/queue-test`/`mix test`; investigate any failures before completion. If a test-only barrier needs adjustment, update this same test file and repeat the affected checks. Commit the test change with the verification results.
