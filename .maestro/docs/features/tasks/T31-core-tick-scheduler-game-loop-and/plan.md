# Plan: Core tick scheduler (game loop) and system subscriptions
**Status:** Draft
**Task:** T31 Core tick scheduler (game loop) and system subscriptions (#31)
**PRD:** GitHub issue #31@5792ec2

## Global constraints

Sources: issue #31's goal, scope, and AC1–AC6 supplied verbatim by the controller, the approved `qa-plan.md` at `1f5e696` (S1–S10), the "Events, ECS, and game tick" architecture proposal on #28, T30's approved plan, and the code re-read after the merge at `174f9a6`. No UX document exists in this feature folder. This is an in-process, plugin-facing task with no player UI, database, migration, seed/setup assets, test accounts, flags, or sign-off environment.

**Verified project facts.** `AlchemyCore.TickScheduler` is a named, empty GenServer in the sixth root-child slot, after `AlchemyCore.EventBus` and before `AlchemyCore.EntitySupervisor`. `AlchemyCore.PluginSupervisor` loads manifests later, installs `:event_handlers`, then starts plugin workers. `:scheduled_systems` already exists as a registry type but has no execution or metadata contract. T30's bus provides `dispatch/2`, `emit/1`, runtime subscriptions, per-target route serialization, and caught synchronous handler failures. Its runtime subscriptions disappear on a bus subscription-process restart. `Alchemy.Event` requires `type`, `schema_version`, `source`, and exactly one `target` or `topic`.

**Design assumptions to test.** One simulation shard and one active scheduler per VM suffice for #31; cluster leadership and durable tick recovery remain later work. A scheduled system implements `Alchemy.EventHandler.handle_event/2` and receives a tick event, rather than a new callback. The first emitted tick is number 1; scheduled system divisors use `rem(tick_number, divisor) == 0`. A restart resets the counter and logical game time to zero; no persistence guarantee is made. These choices fit the supplied issue text and approved scenarios.

### 1. Monotonic cadence and deterministic time seam

Use a clock injected as `clock: {module, state}`. The behaviour requires `monotonic_ms(state) :: integer()` and `send_at(state, pid, message, deadline_ms) :: reference()`; the scheduler passes the same state to both callbacks. Production defaults to `{AlchemyCore.TickScheduler.Clock.System, nil}`, whose only time/timer calls are `System.monotonic_time(:millisecond)` and `Process.send_after(pid, message, deadline_ms, abs: true)` with an absolute monotonic deadline. The test clock advances monotonic time and releases due timer messages without sleeping. Wall-clock time is never used for deadlines. Anchor the next deadline to the previous intended deadline, and on a late wakeup advance it to the first future deadline. Increment the public tick number once per scheduler wakeup, yielding contiguous observed tick numbers under light load. The tick payload contains `number`, `game_time_ms`, and `scheduled_at_ms` in the injected monotonic clock's domain; it is logical shard time, not UTC. Under normal cadence `game_time_ms = number * interval_ms`; after globally missed deadlines, advance game time by the skipped slots so it still represents intended elapsed shard time. Thus `game_time_ms` can be ahead of `number * interval_ms` after a missed global slot, while tick numbers remain contiguous. The test fixture can change a separate fake wall-clock value for S7; the production clock never reads it. Add a source-level assertion that the production adapter uses only `System.monotonic_time/1` and `Process.send_after/4` with `abs: true` for time and timers.

Set `config :alchemy_core, AlchemyCore.TickScheduler, interval_ms: 100` in a **new** block in `config/config.exs`. The scheduler reads this on start; `start_link/1` accepts `interval_ms:`, `clock:`, and `name:` overrides. The default `name:` is `AlchemyCore.TickScheduler`; `name: nil` starts an unnamed isolated instance. `subscribe_system(spec, server \ __MODULE__)` and `unsubscribe_system(id, server \ __MODULE__)` address either the registered scheduler or an isolated instance. Require a positive integer interval. For real-timer S1/S9 measurements use a CI-tolerant mean interval range of ±30% over 100 ticks, with a short interval of at least 10 ms; virtual-clock assertions should be exact. Use monotonic arrival timestamps, never wall time. This is a test tolerance, not a per-tick service-level guarantee.

Rejected: `DateTime.utc_now/0` or repeated `Process.sleep/1` as the cadence source; wall-clock corrections and handler work would drift the loop. Rejected: a fixed constant interval; S9 requires configuration.

### 2. Per-system skip policy and bounded work

Keep one in-flight dispatch per system and **no pending tick queue** for that system. At each tick, a system with a matching divisor is dispatched only if idle. If busy, skip that delivery; do not re-invoke concurrently or replay missed ticks after completion. The next eligible tick after completion is its next opportunity. A handler blocked for more than three intervals therefore cannot accumulate three or more pending deliveries. The scheduler never waits for a handler or a bus route call. Its own timer messages are tokenized: accept only the current deadline token, schedule at most one timer, and discard stale timer messages. On a scheduler wakeup delayed across multiple global deadlines, skip those deadline slots (record them in telemetry) and schedule the first future slot; do not enqueue catch-up timer messages. Each in-flight task may add at most one result and one monitor message; thus scheduler-generated pending messages are bounded by `3 + 2 * active_system_count` (one cadence timer, at most one bus-monitor notification and one reconciliation retry, plus task result/monitor pairs), excluding external API calls. State is O(number of subscribed systems), not O(elapsed ticks). Mailbox proof for S4 checks this concrete bound under an induced overrun; it cannot prove an asymptotic bound for all external messages.

Emit exactly these `:telemetry` events, with integer millisecond measurements and metadata `%{shard: :default, tick_number: number}` plus `system_id` when applicable:

| Event | Measurements | When |
|---|---|---|
| `[:alchemy, :tick_scheduler, :tick, :duration]` | `%{duration_ms: non_neg_integer}` | Once per scheduler wakeup, measuring scheduler bookkeeping and dispatch-start work, excluding system handler runtime. |
| `[:alchemy, :tick_scheduler, :tick, :lag]` | `%{lag_ms: non_neg_integer}` | Once on **every** wakeup, including `%{lag_ms: 0}` when on time, and once per system dispatch completion. Wakeup lag is `max(0, actual_ms - intended_deadline_ms)`; completion lag is `max(0, completion_ms - scheduled_at_ms)`. |
| `[:alchemy, :tick_scheduler, :tick, :skipped]` | `%{count: pos_integer}` | For each skipped eligible system delivery (`system_id` present), or once for missed global deadline slots (`system_id` absent). No event for a nonmatching divisor. |

S4/S10 should assert skipped `count` against the deliberately advanced eligible ticks, plus a nonnegative lag measurement. A slow handler need not make the scheduler late: system-specific lag is measured as `max(0, now_ms - scheduled_at_ms)` at dispatch completion and emitted on the same `:lag` event with `system_id`; that makes slow-work telemetry deterministic. A crash reports the same completion lag measurement and does not suppress tick-duration telemetry.

Rejected: coalescing to the latest pending tick; it requires a pending slot and changes the first delivery after a slow handler. Rejected: unbounded bus async delivery; its default queue limit of 1,000 is unsuitable for tick overload.

### 3. Bus delivery and crash isolation

Each eligible system dispatch runs in a short-lived task started with `Task.Supervisor.async_nolink/2` under a new named `AlchemyCore.TickScheduler.DispatchSupervisor` (`Task.Supervisor`, temporary tasks). Add this **single child immediately after** `AlchemyCore.TickScheduler` in `application.ex`; keep the scheduler's registered name and existing child-list position. The scheduler owns per-system busy state and tracks each task monitor ref with its system ID and tick number. It clears busy on the matching successful task result or clean `:DOWN` only; result/`:DOWN` messages for stale refs are ignored. On an abnormal task `:DOWN` without a completion result, tear down that system route before clearing busy, so a task dying during timeout cleanup cannot release stale queued work. A task calls `AlchemyCore.EventBus.dispatch/2` with a finite configurable timeout (default 5 seconds), so scheduler handlers never execute inside the scheduler process. On `{:error, :timeout}`, the task must call `EventBus.stop_route({:target, {:scheduled_system, id}})` before reporting completion. The scheduler keeps busy until route teardown has completed; if teardown fails, it keeps busy and retries cleanup rather than allowing stale route work to run behind a new tick. T30 leaves a timed-out `{:dispatch, event}` in the route mailbox, so merely clearing busy would violate the queue bound. A handler raise/throw/exit is caught by T30's synchronous subscription invoker and becomes a dispatch error; even a task or route crash only clears that system's in-flight state. Other systems continue receiving ticks. The scheduler itself remains alive and retains tick numbering. Catch a `:noproc` exit from `Task.Supervisor.async_nolink/2` when the dispatch supervisor is unavailable; record a failed dispatch and keep the scheduler alive. The next eligible tick may retry after the supervisor returns.

Use an `Alchemy.Event` with `type: :system_tick`, `schema_version: 1`, `source: {:tick_scheduler, :default}`, `target: {:scheduled_system, system_id}`, and the tick payload above. Install one **synchronous** event-bus subscription filtered by both `type` and `target` for each system. The system module's `handle_event/2` receives its declared `config`. A system emits ordinary entity-targeted events using `EventBus.emit/1` from inside its handler; T30 propagates causation and correlation IDs and serializes events to the same entity target. It must not call `dispatch/2` from inside the handler, because T30 rejects nested dispatch. S5 asserts target-side serial handling and route sequence, without assuming cross-route order.

Use the scheduler-owned runtime `subscribe_system(spec, server \ __MODULE__)` / `unsubscribe_system(id, server \ __MODULE__)` API for tests and future callers. Specs contain unique `id`, handler `module`, positive `divisor` (default 1), and optional `config`; reject invalid values and duplicate IDs. Subscription changes and tick state are serialized through the scheduler GenServer. Monitor the `AlchemyCore.EventBus.Subscriptions` PID. On its `:DOWN`, mark bus subscriptions unavailable, retry locating the replacement while it is absent, then re-subscribe scheduler-owned runtime IDs before resuming their dispatch. Treat `{:already_subscribed, id}` as success only for IDs already owned by this scheduler instance. The bus also restores plugin subscriptions from the registry. If dispatch returns `{:ok, event, []}`, treat it as `:no_subscriber`, emit failure telemetry, and trigger the same reconciliation; a nominal bus success with no handler must not count as delivered. Reconciliation refreshes the full plugin bus snapshot from ordinary and synthetic registrations in the registry, then re-subscribes this scheduler's runtime IDs. Retry while the subscription process is absent. A dispatch error, timeout, or `:no_subscriber` is logged and reported with `[:alchemy, :tick_scheduler, :system, :failed]`, measurements `%{count: 1}`, metadata including `system_id`, `tick_number`, and `reason`; no retry of that tick. S4 includes a handler blocked beyond the configured dispatch timeout: assert route teardown precedes busy clearing and no stale tick replays after the handler is released. Tests should keep isolated scheduler instances and unique bus subscription IDs, and clean them up.

Rejected: direct `module.handle_event/2` calls from the scheduler; they bypass the bus and let a blocked or crashing handler affect cadence. Rejected: one shared tick topic with async subscribers; T30 would queue independent deliveries before the scheduler can enforce per-system skip semantics.

### 4. Manifest contract and startup

Define `:scheduled_systems` registration metadata as a map with `:every` (positive integer divisor, default 1) and `:config` (any term, default `nil`). The public contract and S8 fixture use `:every`; the runtime API calls the same value `:divisor`. A bare registration remains valid with `every: 1`, preserving the existing `AllTypes` fixture. Its module must implement `Alchemy.EventHandler.handle_event/2`. Validate metadata and handler in `PluginLoader.validate_registration/3` before installing any scheduled system; add a specific `PluginLoader.Error` message clause for `{:invalid_scheduled_system, detail}`. Invalid declarations fail plugin startup with a tagged error and cannot leave a partial active set. The plugin registry retains original registrations. Plugin startup installs the scheduled systems after event handlers and before plugin workers; on bus restart, derive/reinstall their filtered bus subscriptions from `PluginRegistry.all(:scheduled_systems)`, as T30 already restores ordinary plugin handlers from the registry. Use one pure conversion function to turn scheduled registrations into synthetic `:event_handlers` registrations with `mode: :sync`, an exact `type`/`target` filter, and their original module and config. Both `PluginSupervisor` installation and `EventBus.Subscriptions.init/1` recovery call that same function. Reserve distinct bus subscription IDs such as `{:plugin, owner, {:scheduled_system, key}}`; reject a collision with an ordinary event-handler ID before installation. Keep scheduled-system IDs stable as `{owner, key}`. Ensure synthetic subscriptions are included in the same plugin snapshot as ordinary event handlers so a replacement does not erase one set. Scheduler `init/1` rebuilds its plugin systems from `PluginRegistry.all(:scheduled_systems)` if the registry already exists (the registry safely returns `[]` before plugin startup). After successful bus installation, `PluginSupervisor` calls scheduler activation with the **whole** plugin set, replacing its prior plugin systems atomically; repeating activation is idempotent and leaves runtime systems untouched. This also restores plugin schedules if the scheduler restarts after plugin startup. This is additive to `Alchemy.Plugin` and `Alchemy.Plugin.Registration`; do not change existing event-handler metadata rules.

Rejected: requiring plugin authors to call the scheduler themselves; manifest registration is an acceptance criterion. Rejected: a separate scheduled-system callback behaviour; `Alchemy.EventHandler` already expresses the bus contract.

### 5. Integration and validation boundaries

Do not edit `entity_supervisor.ex` or `registries.ex`. Do not alter T32's scheduler registered name or move its child. T3 appends a separate `TcpListener` config block; the scheduler block must be independent. Keep plugin changes additive. This task uses T30's in-memory bus; it needs no Postgres queue, persistence, migration, or entity implementation. A bus outage makes tick delivery best effort and increments failure telemetry; the scheduler keeps time and resumes after subscriptions reconcile. A scheduler restart resets tick number and game time, then reloads plugin schedules from the registry; downstream durable calendar work must address persistence separately.

Task 1 writes **failing tests for all S1–S10** before implementation; later tasks must not weaken those assertions. Use the approved QA file names and T30's barriers/telemetry helper patterns. For S4/S6/S10, avoid wall-time sleeps by advancing the test clock and using explicit handler barriers. Include an S4 variant blocked past the configured dispatch timeout, plus a bus-restart reconciliation test that kills `EventBus.Subscriptions`, observes re-subscription and `:no_subscriber` failure telemetry, and verifies later ticks resume. For S9, use separate starts with different `interval_ms`. For S8, use the existing peer-startup fixture pattern. Development tasks run targeted tests, `mix compile --warnings-as-errors`, and `mix format --check-formatted`; QA runs the full `mix test` once at the required cheapest cloud tier before PR. No port should be hard-coded; load `.env.worktree` if any integration test starts a service. Document the skip policy, config key, event payload, and telemetry in `README.md` or scheduler moduledocs.

## Waves

Wave 1 establishes failing acceptance tests. Waves 2–4 implement the clock, scheduler, bus integration, and plugin loading in dependency order. Wave 5 documents the finished contract. Wave 6 verifies it before PR.

### Task 1. Write failing scheduler, plugin, and telemetry scenarios
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/tick_scheduler_cadence_test.exs, apps/alchemy_core/test/tick_scheduler_divisor_test.exs, apps/alchemy_core/test/tick_scheduler_overrun_test.exs, apps/alchemy_core/test/tick_scheduler_event_ordering_test.exs, apps/alchemy_core/test/tick_scheduler_crash_isolation_test.exs, apps/alchemy_core/test/tick_scheduler_monotonic_test.exs, apps/alchemy_core/test/plugin_scheduled_systems_test.exs, apps/alchemy_core/test/tick_scheduler_telemetry_test.exs, apps/alchemy_core/test/tick_scheduler_bus_restart_test.exs, apps/alchemy_core/test/support/fixture_plugins.ex, apps/alchemy_core/test/support/tick_clock.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10

Write assertions against the exact contracts above. Use a controlled timer and monotonic source for S1/S4/S7/S9, a blocked handler barrier for S4 including a variant that exceeds the configured dispatch timeout and proves stale route work is discarded, and two entity events sharing one target for S5. Add the bus-restart test in this task; Task 3 owns making it pass. Assert scheduler PID stability and healthy-system continuity in S6. S8 must exercise configured plugin loading, not a direct scheduler call. Keep fixtures isolated and remove telemetry handlers/subscriptions after each test. Confirm tests fail for the missing scheduler behavior, not for unrelated setup failures.

### Task 2. Implement monotonic scheduling and overrun state
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy_core/tick_scheduler.ex, apps/alchemy_core/lib/alchemy_core/tick_scheduler/clock.ex, config/config.exs
**Covers:** S7, S9

Add the exact injectable clock, deadline token, tick counter, divisor matching, skip accounting, and configuration validation. Keep the default registered name while allowing `name:` for isolated instances. Ensure one current timer and zero pending deliveries per system. S1 and S10 acceptance waits for Task 3 to install the bus delivery path; Task 2 independently establishes S7/S9 through clock and cadence telemetry.

### Task 3. Route system ticks through the event bus with isolated dispatch
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2
**Files:** apps/alchemy_core/lib/alchemy_core/application.ex, apps/alchemy_core/lib/alchemy_core/tick_scheduler.ex, apps/alchemy_core/lib/alchemy_core/tick_scheduler/dispatch_supervisor.ex, apps/alchemy_core/lib/alchemy_core/tick_scheduler/system_subscription.ex, apps/alchemy_core/test/supervision_order_test.exs, apps/alchemy_core/test/tick_scheduler_bus_restart_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S10

Create the one new `Task.Supervisor` child immediately after TickScheduler. Update `supervision_order_test.exs` to expect eleven children in that order. Provide runtime system subscriptions, one `async_nolink` task per idle eligible system, finite bus dispatch timeout, matching task-ref tracking, route teardown on timeout, and failure/lag telemetry. Catch dispatch-supervisor `:noproc` exits. Monitor and reconcile T30 subscriptions after bus restarts, retrying while absent, and treat an empty dispatch result as `:no_subscriber`. Own the new bus-restart test. Test the scheduler mailbox bound while the handler is blocked.

### Task 4. Activate manifest scheduled systems at plugin startup
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 1, 3
**Files:** apps/alchemy_core/lib/alchemy_core/plugin_loader.ex, apps/alchemy_core/lib/alchemy_core/plugin_supervisor.ex, apps/alchemy_core/lib/alchemy_core/event_bus/subscriptions.ex, apps/alchemy_core/lib/alchemy_core/tick_scheduler.ex, apps/alchemy_core/lib/alchemy_core/tick_scheduler/system_subscription.ex, apps/alchemy_core/lib/alchemy/plugin.ex, apps/alchemy_core/lib/alchemy/plugin/registration.ex, apps/alchemy_core/test/support/fixture_plugins.ex
**Covers:** S2, S3, S6, S8

Validate scheduled metadata and module callback in `PluginLoader.validate_registration/3` with a specific `PluginLoader.Error` clause. Use the shared pure synthetic-registration converter in plugin startup and bus recovery; install generated filtered subscriptions alongside ordinary plugin handlers, then replace the scheduler plugin set idempotently. Preserve the bare `AllTypes` registration default. Make scheduler restart restore systems from the registry and fail startup cleanly for invalid metadata.

### Task 5. Document the scheduler contract
**Role:** tech-writer
**Tier:** pool
**Wave:** 5
**Depends on:** 2, 3, 4
**Files:** README.md, apps/alchemy_core/lib/alchemy_core/tick_scheduler.ex, apps/alchemy_core/lib/alchemy/plugin/registration.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10

Document cadence tolerance, `interval_ms`, `:every`, bus event shape, skip and crash behavior, clock seam, all exact telemetry names and measurements, and restart semantics.

### Task 6. Verify the full scheduler contract
**Role:** qa
**Tier:** pool
**Wave:** 6
**Depends on:** 1, 2, 3, 4, 5
**Files:** none
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10

Run only the full `mix test` once before PR. Dispatch QA on the cheapest cloud tier, named by the controller at dispatch; the plan keeps `Tier: pool`. Report failures for correction without weakening Task 1's tests.
