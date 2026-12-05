# Plan: Postgres notifier-based queued message handling
**Status:** Draft
**Task:** T4 Postgres notifier-based queued message handling (#4)
**PRD:** GitHub issue #4@b3598fa

## Global constraints

Sources: issue #4's scope, exclusions and AC1–AC8, the "Postgres notifier queue" section of issue #28, and the approved `qa-plan.md` @ `5da078b` (S1–S8). GitHub was unavailable in this worktree; the controller supplied the issue and architecture text through Maestro. All scenarios are automated core tests, with no user-facing sign-off or UX document. Task 1 alone writes failing tests for all eight scenarios. Later tasks may add supporting assertions but must not weaken those tests.

Verified on this worktree: `Alchemy.Repo` is an Ecto Postgres repo; `AlchemyCore.Migrator` runs core migrations; `Alchemy.TestSupport.setup_database!/1` migrates then switches the test Repo to manual SQL sandbox; `AlchemyCore.Notifier` is a placeholder root child after the Repo and before `EventBus`; `EventBus.dispatch/2` is an in-memory validated sync API; `Connection.push/2` returns `:ok` when the presentation message enters its transport queue and `{:error, :closed | :slow_client}` otherwise. There is no durable session-to-connection registration yet. `bin/setup` and `compose.yaml` use the worktree's `DB_PORT` and provision `alchemy_test` idempotently. These facts are distinct from the design below.

Scope is durable typed inbound commands and outbound presentation messages crossing process or node boundaries. The queue table is authoritative; `NOTIFY` is a wakeup hint carrying only a message ID. Local entity/ECS work stays on the in-memory event bus. Do not queue raw Telnet bytes, build a persistent mailbox, add event sourcing (#22), or introduce multi-node route ownership. The single simulation shard assumption means workers may run on several nodes but route delivery has one logical destination supplied by the application.

**Concurrent work.** T31 owns `tick_scheduler.ex`, T32 owns `entity_supervisor.ex` and entity internals, and T6 owns Telnet protocol integration. Do not edit their files. `application.ex` is a shared root-composition file: preserve the existing child order and `AlchemyCore.Notifier` child ID, replacing that child's internal supervision only. `config/runtime.exs` is also shared; put queue defaults in notifier modules and allow explicit start options so this task needs no config edit. Avoid `connection.ex` by adding a separate session binding module that stores a stable session ID plus incarnation token and a monitored connection pid. Future login code calls that module; this task's tests bind connections directly. No migration runs at application boot.

The root supervisor starts the notifier before the event bus. Workers may start, but they must not claim inbound messages until the bus is ready; readiness failure postpones a claim without consuming an attempt. If the bus disappears after a claim, release that lease conditionally, undo that claim's attempt increment, and postpone it with a bounded retry delay. This is a transient dependency result, not a poison handler failure. This preserves queued inbound messages through normal boot and bus restarts without changing root child order.

**Database and test discipline.** Use one new core migration under `apps/alchemy_core/priv/repo/migrations`, after the baseline migration. Setup remains committed, repeatable and idempotent through `bin/setup`; no manual SQL, database creation or port selection. Read `DB_PORT` from the environment or `.env.worktree`, never from a hard-coded default. Tests that exercise workers or `LISTEN` must use committed rows visible to independent Postgres connections; a sandbox checkout in the test process cannot stand in for that. Use a dedicated test repo or shared mode only for setup, then explicitly commit before waking workers; isolate cases with unique route keys and clean them after stopping all workers. Do not disable the test sandbox globally. A dedicated listener uses a direct Postgrex connection with the same local Repo connection settings, outside the sandbox pool. Tests expose listener readiness and a pause/disconnect hook, restore config, and detach telemetry handlers in `on_exit`.

**Queue contract and invariants.** `AlchemyCore.Notifier.enqueue/1` accepts a map with `direction: :inbound | :outbound`, a nonempty binary `route_key`, a typed `message_type` (existing atom), JSON-compatible semantic `payload`, and `schema_version: 1`; outbound also requires `session_id` and `session_incarnation`. It returns `{:ok, %{id: uuid, route_key: key, sequence: positive_integer}}` only after the row and `pg_notify` transaction commit, or `{:error, reason}`. Payload validation occurs before insert. No executable terms or arbitrary atom creation are decoded from the database. A receiver gets the stable message ID, direction, route, sequence and decoded payload, and returns `:ok` only after acceptance. Inbound's production receiver maps an allowlisted type to `EventBus.dispatch/2`; outbound's receiver resolves the exact session ID/incarnation binding and calls `Connection.push/2`. A closed or replaced connection never receives an earlier incarnation's message. Acknowledgement means `EventBus.dispatch` accepted the command or `Connection.push` handed presentation to the transport, not that a socket client received it. Consumers that need logical exactly-once effects must deduplicate by message ID.

Inbound events carry `queue_message_id` in their payload for receiver deduplication; the event bus still assigns its own event ID under the existing envelope contract. The queue does not pretend that a fresh bus event ID is stable across retries.

Postgres `clock_timestamp()` is the authority for `available_at`, `lease_expires_at`, `expires_at`, retry timing and metrics age. Defaults: poll every 1 second; lease 30 seconds; receiver timeout 10 seconds; maximum 3 attempts; exponential retry delay capped at 30 seconds; closed-session outbound TTL 5 minutes from enqueue. All are overridable in test worker options with validation (`receiver_timeout < lease_duration`); production defaults are documented. Expiry is terminal even if its route is blocked. A receiver failure or timeout never acknowledges. A stale attempt may finish after lease loss, but its ack is rejected by the owner token; duplicate delivery remains possible and must be deduplicated by consumers.

Metrics use a read-only `Notifier.metrics/0` collector and `[:alchemy, :notifier, :metrics]` telemetry snapshot, rather than adding an HTTP service. `queue_depth` counts nonterminal pending, delayed and leased rows. `oldest_message_age_ms` is `clock_timestamp() - min(inserted_at)` over those same rows, zero for an empty queue. `attempt_count` sums all claim attempts, `failure_count` sums persisted failed attempts (including expired leases once reconciled), and `dead_letter_count` counts rows currently in dead-letter. Terminal acknowledged, expired and dead-letter rows do not count toward depth or age. Transition events are `[:alchemy, :notifier, :message, :claimed]`, `:acked`, `:failed`, `:dead_lettered` and `:expired`, each with `%{count: 1}` and message ID/route/sequence metadata; the `:failed` event fires once per failed attempt, including lease timeout reconciliation. A metrics query failure returns `{:error, :database_unavailable}` and does not publish a false snapshot.

Run `bin/setup`, then source `.env.worktree` and run focused tests plus `mix test`, `mix compile --warnings-as-errors`, and `mix format --check-formatted`. The mandated pre-PR QA run of `mix test` belongs to the controller's later `qa` dispatch. No code or tests are changed by this plan.

### 1. Persist route sequence and serialize claims in Postgres

Add `notifier_routes(route_key primary key, last_sequence)` and `notifier_messages` with UUID ID, direction, route key, per-route sequence, message type, JSONB payload, schema version, session ID/incarnation, state, availability/lease/expiry times, lease owner token, attempts, failure count, last error and timestamps. Unique `(route_key, sequence)`; index claimable state/availability and route order. One enqueue transaction locks or upserts its route counter row, increments sequence, inserts the message, and calls `pg_notify('alchemy_notifier', id)`; PostgreSQL publishes on commit. The route counter lock makes sequence match commit order on that route. A rollback creates neither a row nor a visible notification.

Claim only the earliest nonterminal row for a route. The SQL candidate query uses `NOT EXISTS` for an earlier same-route row in `pending` or `leased` state, then `FOR UPDATE SKIP LOCKED` on the head row, and atomically sets state `leased`, a fresh owner token, DB-time expiry and incremented attempts. A live unexpired lease blocks that route while other route heads remain eligible. `SKIP LOCKED` prevents duplicate claims of the same head; the `NOT EXISTS` sequence gate prevents a later row from overtaking it. Only a current owner token can ack, fail, renew or expire a lease. Treat lost leases as failed attempts in a transaction before reclaim. A terminal row (`acked`, `dead_letter`, `expired`) no longer gates later sequence numbers; dead-letter is retained for inspection. Reconcile expired leases and message TTLs on every poll, including when no notification arrives. Validate this SQL with concurrent transactions in S3/S4, including a locked first route and a second route that progresses.

Rejected: `SKIP LOCKED` alone, because it lets a later row on the same route overtake a locked head. Rejected: holding a database lock across receiver execution, because slow transports would hold transactions and block unrelated database work. Rejected: a node-local route lock, because it does not serialize workers on different nodes.

### 2. Use a dedicated listener and polling workers

Make `AlchemyCore.Notifier` a supervisor under its existing root child ID. Its children are a listener and a bounded worker pool/poller. The listener uses `Postgrex.Notifications` (a dedicated non-sandbox connection), subscribes to one fixed channel, reports ready only after `LISTEN` succeeds, and reconnects with bounded backoff. On every initial listen and reconnect, it asks workers to drain once, because notifications during a gap are lost. Notification payload is only a hint; workers always re-read the table and do not trust it as a row snapshot. Poll every configured interval regardless of listener state. Limit concurrent claims to the configured pool size; process one claimed row per worker at a time. The poller remains alive when the listener disconnects. Failures of one delivery do not stop the supervisor.

Rejected: an in-memory queue as the primary store, because it loses data on process or node failure. Rejected: relying on LISTEN alone, because notifications are transient. Rejected: using the Ecto sandbox connection for LISTEN, because it is not a stable independent session and cannot observe uncommitted rows correctly.

### 3. Bound retries and surface database failure

On receiver `:ok`, ack conditionally by message ID and lease owner. On explicit error/timeout, increment persisted failure count, clear lease and set `available_at` with DB-time backoff. Once `attempts >= max_attempts`, set `dead_letter`, emit the failure and dead-letter events, and let the route advance. A worker crash leaves the lease; poll reconciliation records its failure when the lease expires. A last-attempt crash dead-letters during reconciliation. A closed session returns a retryable `:closed_session` until TTL; at `expires_at`, transition to `expired` and let the route advance. Never reroute to a new incarnation.

`enqueue/1` uses a finite Repo query timeout and returns a tagged database error on connection failure, pool timeout or transaction rollback. It never returns a success-shaped result before commit. The worker pool stops claiming while Postgres is unavailable, logs/telemeters the outage once per state transition, and resumes via polling after recovery; callers receive explicit failure/backpressure instead of an in-memory durability claim. Keep connection failure handling narrow enough that validation errors remain distinguishable.

Rejected: infinite retries, which trap a route behind poison work. Rejected: dropping closed-session messages immediately, because v1 requires the documented TTL and an observable expired terminal state.

### 4. Keep transport binding outside the queue row

Add a monitored `SessionRoutes` registry keyed by `{session_id, incarnation}`. Binding and unbinding are explicit lifecycle calls; a process DOWN removes its binding. Outbound queue rows keep only stable identifiers, never pid serialization. The receiver resolves that exact key immediately before `Connection.push/2`. Tests may bind a controllable receiver in place of a socket; production can bind at login when that integration lands. Inbound messages build a validated `Alchemy.Event` for `EventBus.dispatch/2`, using the message ID as deduplication key in the boundary's handling contract. Unknown or unsupported type/schema fails delivery and eventually dead-letters, with no dynamic atom creation. The queue has no role in the local entity event path.

Rejected: storing a pid in Postgres, because a pid is not stable across nodes or restarts. Rejected: changing `Connection` or Telnet protocol code during T6; a standalone binding API gives a stable interface for later login integration.

## Waves

Waves are sequential because each implementation task depends on the prior queue contract or files. Task 1 is alone in wave 1 and owns all automated scenario tests. Later tasks together cover S1–S8. Keep each wave's edits within its listed files; if a shared file changes in a sibling worktree, merge that file deliberately after its work lands.

### Task 1. Write failing integration tests for S1–S8
**Role:** qa
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/notifier_delivery_test.exs, apps/alchemy_core/test/notifier_poll_fallback_test.exs, apps/alchemy_core/test/notifier_lease_retry_test.exs, apps/alchemy_core/test/notifier_route_ordering_test.exs, apps/alchemy_core/test/notifier_dead_letter_test.exs, apps/alchemy_core/test/notifier_unavailable_test.exs, apps/alchemy_core/test/notifier_metrics_test.exs, apps/alchemy_core/test/notifier_expiry_test.exs, apps/alchemy_core/test/support/notifier_case.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8

Create test-generated typed inbound/outbound fixtures with unique route keys and stable message IDs. `NotifierCase` provisions committed rows on an independent local test connection, synchronizes workers with receiver barriers, and cleans routes after worker shutdown. S1 waits for LISTEN readiness and proves delivery before a deliberately long poll interval. S2 disconnects only the listener and proves poll fallback. S3 checks the same message ID is reclaimed by a second owner after DB-time lease expiry, while a deduplicating receiver applies the logical effect once. S4 checks exact sequence and no concurrent same-route claim, with another route progressing while the first is blocked. S5 checks attempt limit, failure/dead-letter telemetry and later same-route progress. S6 uses an unavailable local endpoint with bounded timeout and asserts no success result. S7 checks exact metric definitions above with controlled timestamps/states. S8 binds a session incarnation, closes it, binds a replacement, and proves original outbound reaches `expired` after TTL without reaching replacement. Use robust time margins and explicit barriers; no narrow sleeps. Confirm all eight new tests fail for missing implementation while existing tests remain green.

### Task 2. Add queue schema and persistence contract
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/priv/repo/migrations/20261205000000_create_notifier_queue.exs, apps/alchemy_core/lib/alchemy_core/notifier/message.ex, apps/alchemy_core/lib/alchemy_core/notifier/store.ex
**Covers:** S3, S4, S5, S6, S7, S8

Create the two tables, constraints and indexes from decision 1. Implement validation/serialization, transactional enqueue with `pg_notify`, sequence assignment, claim, conditional ack/fail, expiry and lease reconciliation in `Store`. Use parameterized SQL for the head-of-route claim and DB time for all state transitions. Keep retry policy in a small explicit function. Run migration twice through `AlchemyCore.Migrator.up/3` to prove idempotence, then focused S3–S8 tests; delivery tests remain red until workers exist.

### Task 3. Implement listener, worker and public notifier API
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2
**Files:** apps/alchemy_core/lib/alchemy_core/notifier.ex, apps/alchemy_core/lib/alchemy_core/notifier/listener.ex, apps/alchemy_core/lib/alchemy_core/notifier/worker.ex, apps/alchemy_core/lib/alchemy_core/notifier/poller.ex, apps/alchemy_core/lib/alchemy_core/notifier/delivery.ex
**Covers:** S1, S2, S3, S4, S5, S6

Replace only the notifier placeholder's internal implementation, preserving `application.ex` child order and ID. Add a ready signal and controlled listener pause/disconnect for tests. Use a bounded worker pool, wake on notifications and boot/reconnect, and poll continuously. Implement delivery timeout, conditional ack and retry transitions. Run focused S1–S6, then stress S3/S4 with repeated runs to expose lease and FIFO races.

### Task 4. Bind sessions and expire closed outbound work
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 1, 2, 3
**Files:** apps/alchemy_core/lib/alchemy_core/notifier/session_routes.ex, apps/alchemy_core/lib/alchemy_core/notifier/delivery.ex, apps/alchemy_core/lib/alchemy_core/notifier.ex
**Covers:** S3, S8

Implement session ID/incarnation binding with process monitoring. Wire outbound presentation to exact-incarnation lookup and `Connection.push/2`; `:ok` is transport handoff. Ensure `:closed_session` retries until DB-time expiry, then transitions terminal without delivering to a replacement. Use message ID on receiver calls so consumers can deduplicate. Run S8 and S3, plus existing connection lifecycle tests.

### Task 5. Expose queue metrics and operational documentation
**Role:** dev
**Tier:** pool
**Wave:** 5
**Depends on:** 1, 2, 3, 4
**Files:** apps/alchemy_core/lib/alchemy_core/notifier/metrics.ex, apps/alchemy_core/lib/alchemy_core/notifier.ex, README.md
**Covers:** S5, S6, S7, S8

Implement `Notifier.metrics/0` with the exact depth, age, attempts, failure and dead-letter definitions in Global constraints, and emit the snapshot telemetry event. Document the enqueue/receiver contract, at-least-once/dedup rule, FIFO gate, retry and terminal policy, closed-session TTL, Postgres outage response, LISTEN/poll recovery and metric names. Run S5–S8 and the full suite. Then run `mix compile --warnings-as-errors` and `mix format --check-formatted`. Use `bin/setup` to provision the local database before tests; do not add manual setup steps.
