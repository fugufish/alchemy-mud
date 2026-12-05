# QA Plan: Postgres notifier-based queued message handling
**Status:** Approved
**Task:** T4 Postgres notifier-based queued message handling (#4)
**PRD:** GitHub issue #4@b3598fa

## Scenarios

| Id | Scenario | Source | Mode | User-facing | Test |
|---|---|---|---|---|---|
| S1 | Start a worker subscribed to a test route with a poll interval long enough to distinguish polling from wakeup. Enqueue a typed message while the worker is listening. Expected: it is claimed and delivered promptly through the notification wakeup, before the poll interval elapses. | AC1 | automated | n | `apps/alchemy_core/test/notifier_delivery_test.exs` — use a receiver message barrier and assert delivery occurs before the configured poll interval. |
| S2 | Start the queue worker with its notifier listener disconnected while its poller remains active. Enqueue a message and allow one poll interval to pass. Expected: the message is eventually claimed and delivered without a notification. | AC2 | automated | n | `apps/alchemy_core/test/notifier_poll_fallback_test.exs` — disable/restart the listener while retaining the poller, then assert delivery after a poll tick. |
| S3 | Claim a message with worker A, simulate a crash before acknowledgement, and let the lease expire. Worker B then claims and delivers it. Expected: redelivery is at least once, while a consumer keyed by message ID handles the logical message only once. | AC3 | automated | n | `apps/alchemy_core/test/notifier_lease_retry_test.exs` — assert worker B receives the same message ID after lease expiry and a deduplicating receiver records one handling. |
| S4 | Enqueue messages 1..N on one route while several workers are active, and enqueue messages on a second route with a blocked receiver for the first route. Expected: the first route is observed strictly in sequence order with no concurrent claims for that route; the second route can progress concurrently. | AC4 | automated | n | `apps/alchemy_core/test/notifier_route_ordering_test.exs` — coordinate receivers with barriers, assert exact per-route sequence and overlapping progress across routes. |
| S5 | Make delivery fail repeatedly for a poison message until it exceeds the configured retry limit, then enqueue a later message on that route. Expected: the poison message enters dead-letter, the dead-letter/failure metric is emitted, and the documented terminal-message policy advances the route so the later message is not blocked forever. | AC5 | automated | n | `apps/alchemy_core/test/notifier_dead_letter_test.exs` — assert terminal state, attempts/metric, and later same-route delivery. |
| S6 | Make the configured Postgres endpoint unavailable and call the enqueue API. Expected: it returns an error or bounded backpressure result; it never reports enqueue success when no durable row was committed. | AC6 | automated | n | `apps/alchemy_core/test/notifier_unavailable_test.exs` — point a dedicated repo/connection at an unavailable local port and assert an explicit failure response, with no success-shaped result. |
| S7 | Enqueue pending, failing, and dead-letter messages with controlled timestamps/states, then scrape the queue metrics endpoint or collector. Expected: oldest-message age, queue depth, failure count, and dead-letter count are present and reflect those records. | AC7 | automated | n | `apps/alchemy_core/test/notifier_metrics_test.exs` — scrape/collect metrics and assert all four metric families and expected values. |
| S8 | Enqueue an outbound presentation message for a session that has closed, then advance/wait beyond the configured message TTL while workers and expiry processing run. Expected: the message reaches the terminal expired state and is not delivered to a replacement session. | AC8 | automated | n | `apps/alchemy_core/test/notifier_expiry_test.exs` — assert terminal expired state after TTL and absence of delivery. |

## Risk areas

- **Lease races (S3, S4).** Concurrent claim, acknowledgement, and expiry transactions can allow duplicate active claims or acknowledge the wrong attempt. Tests should synchronize claim/ack boundaries and assert the database lease owner and message ID, not rely only on observed callbacks.
- **NOTIFY reconnect (S1, S2).** Notifications are transient, and listener startup/reconnect can race with enqueue. S1 should establish LISTEN readiness before enqueue; S2 should prove poll fallback using a deliberately disconnected listener and a bounded wait.
- **Clock skew and time boundaries (S3, S8).** Availability, lease expiry, and TTL decisions must use a consistent clock source (prefer database time). Avoid sleeps at exact boundaries; use injectable clocks or timestamps safely before/after the threshold and assert the documented policy.
- **SQL sandbox versus LISTEN connections (S1, S2, S7).** A dedicated listener connection may not share the test transaction or sandbox owner. Tests need committed queue rows visible to worker connections, explicit connection lifecycle control, and reliable cleanup so tests do not pass only under a shared sandbox connection.
- **Timing flakiness (S1, S2, S3, S8).** Avoid narrow wall-clock assertions and arbitrary sleeps. Prefer barriers, controllable poll/lease/TTL settings, monotonic deadlines, and generous margins between notification and polling paths.
- **FIFO and dead-letter policy (S4, S5).** `SKIP LOCKED` by itself cannot establish route order. The route gate must prevent later sequence delivery from overtaking earlier pending work; when a message becomes terminal, the documented policy must explicitly permit the route to advance.
- **Metrics semantics (S7).** Define whether age/depth include delayed, leased, expired, and dead-letter rows. The scrape assertions must match that documented definition and avoid leaking telemetry handlers between tests.

### Seed data and fixtures

Use test-generated queue messages with unique route keys and message IDs. Create typed inbound command and outbound presentation payload fixtures using the production schema version; do not seed raw Telnet bytes. For metric coverage, insert or enqueue named pending, failing, and dead-letter fixtures with controlled creation times. Run migrations through the test support helper against the test database. Every scenario that exercises workers or `LISTEN` must use committed rows visible on the independent Postgres connections.

### Accounts

None. These are core library and worker integration tests, with no player-visible flow or authenticated account.

### Flags and config

Use test configuration for short, explicit poll intervals, lease durations, retry limit, and outbound TTL, with enough spacing to distinguish each state transition. Tests must restore global/application configuration after each case. Read the worktree-assigned `DB_PORT` from `.env.worktree` or the environment; never hardcode a Postgres port or use an implicit default.

### Services

Postgres from `compose.yaml` on `127.0.0.1:${DB_PORT}` (`DB_PORT=28022` in this worktree, via `maestro ports`). No web or game listener is needed. Queue workers and the notifier listener are started by the test fixtures against the test Repo.

### Stubs and reset

Use controllable receiver processes for accept, failure, deduplication, and blocking behavior; use real Postgres for row locking, transactions, and `LISTEN/NOTIFY`. Provide a test-only hook to pause or disconnect the listener and a controllable clock where supported. Stop workers/listeners in `on_exit`, delete scenario rows by unique test prefix, detach metric handlers, and ensure the database is clean before each test. Do not stub queue persistence or transaction/lease behavior.

### Setup command

Run `bin/setup` from the umbrella root. It is idempotent and provisions the worktree-local Postgres using the assigned `DB_PORT`.
