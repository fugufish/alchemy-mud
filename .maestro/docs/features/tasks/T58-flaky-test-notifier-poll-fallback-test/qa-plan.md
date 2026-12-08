# QA Plan: flaky-test-notifier-poll-fallback-test
**Status:** Approved
**Task:** T58 flaky-test-notifier-poll-fallback-test (#58)
**PRD:** GitHub issue #58 (acceptance criteria derived from issue)@07b36a1

## Scenarios

| Id | Scenario | Source | Mode | User-facing | Test |
|---|---|---|---|---|---|
| S1 | Poll fallback test controls or explicitly triggers poll timing so delivery outcome does not depend on alignment with a wall-clock tick or a 300 ms race window. | AC1 | automated | n | `apps/alchemy_core/test/notifier_poll_fallback_test.exs` — `poller delivers while listener reconnect is suppressed` |
| S2 | With listener reconnect suppressed, the test observes no listener delivery and then observes the queued route delivered by the poller. | AC2 | automated | n | `apps/alchemy_core/test/notifier_poll_fallback_test.exs` — `poller delivers while listener reconnect is suppressed` |
| S3 | Notifier changes preserve existing delivery, ordering, retry, expiry, dead-letter, listener, and worker behavior across notifier coverage. | AC3 | automated | n | `apps/alchemy_core/test/notifier_*_test.exs` — all notifier tests |
| S4 | The fallback test is stable over at least 50 repetitions, and the repository's full test workflow passes. | AC4 | automated | n | `apps/alchemy_core/test/notifier_poll_fallback_test.exs` — repeat the fallback case at least 50 times; `bin/queue-test` / `workflow.test_command` — full suite |

## Risk areas

- A deterministic test hook or explicit poll trigger can accidentally test a different path than the periodic poll fallback. Verify that listener delivery remains suppressed and poller delivery is observed for the enqueued route.
- Changes to poll timer scheduling can affect poller cadence, retries, lease recovery, expiry, and shutdown behavior; notifier-wide tests cover these adjacent paths.
- A passing isolated run is insufficient evidence for the reported full-suite timing flake. Require at least 50 consecutive repetitions and the full workflow suite.

### Seed data and fixtures

`AlchemyCore.NotifierCase` starts the test repo, truncates notifier tables during setup and teardown, and tracks notifier processes for cleanup. `enqueue_inbound/2` inserts the inbound command used by the test; `unique_route/0` supplies an isolated route. No external seed data is required.

### Accounts

None. This is a backend ExUnit test.

### Flags and config

No feature flags. The test configures a notifier with `poll_interval_ms: 4_000` and a receiver that sends `{:polled_delivery, delivery}` to the test process. Update this description if implementation changes the timing controls.

### Services

The test requires the configured test PostgreSQL service and the project's normal test dependencies. No web or mud service is used. No dynamic service ports are needed for this non-user-facing test plan.

### Stubs and reset

The test receiver is the local `AlchemyCore.NotifierPollFallbackTest.Receiver`; it records delivery in the test process. `NotifierCase` truncates notifier tables and stops notifier processes on exit. Use the normal test environment reset between repeated executions.

### Setup command

`true` (no interactive setup; test fixtures and service lifecycle are managed by `NotifierCase` and the project's test workflow).
