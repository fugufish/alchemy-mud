# Plan: Core event envelope, dispatch and subscriptions
**Status:** Approved
**Task:** T30 Core event envelope, dispatch and subscriptions (#30)
**PRD:** GitHub issue #30@7ab32f4

## Global constraints

Sources: the acceptance criteria of issue #30, the "Events, ECS, and game tick" section of the architecture comment on #28, and the approved `qa-plan.md` @ `750133b`. That plan defines S1–S11. They are all automated and none is user-facing, so this task needs no UX doc, sign-off accounts, or seed data. The bus is in-memory. It needs no database, migration, or Postgres queue (#4). Event persistence, replay and what survives a restart belong to #22. Entity process trees belong to #21/#32 and ticks to #31.

Verified on this worktree (main @ `7ab32f4`):

- `AlchemyCore.EventBus` is a placeholder `GenServer` and the fifth root child. `AlchemyCore.PluginSupervisor` is the eighth root child, so the bus starts before plugins load.
- `Alchemy.Plugin.Registration.types/0` already includes `:event_handlers`. Its metadata is stored but never executed.
- `PluginLoader.reject_duplicate_keys/1` rejects every duplicate `{type, key}` across all plugins. `PluginSupervisor` installs `{{type, key}, registration}` into a `:protected` ETS `:set`.
- The T2 fixture `AllTypes` registers `:event_handlers` key `:event`, with metadata `%{subscriptions: [:fixture_event], filter: :all, mode: :async}`. `plugin_registries_test.exs` asserts those exact metadata values.
- `ecto` is a direct dependency of core, so `Ecto.UUID` is available. `:telemetry` 1.4.3 is in `mix.lock` only as a transitive dependency.
- Elixir is 1.20.5 and OTP is 29.

Everything else in this section is design for this task, not existing behaviour.

**Coordination with T33.** T33 (Ecto repo) is changing `apps/alchemy_core/lib/alchemy/plugin/manifest.ex`, `application.ex`, `mix.exs` and config at the same time. T30 must not edit `manifest.ex` or `application.ex`. The root child list stays exactly as it is: the `AlchemyCore.EventBus` entry keeps its position and its child id. Only that module's own `child_spec`/`init` changes, from a worker to a supervisor. T30's only `mix.exs` edit is one line that adds `{:telemetry, "~> 1.3"}` to core's `deps`. Calling `:telemetry` while relying on it only as a transitive dependency triggers Elixir's "does not depend on" compile warning. Merge that line by hand if T33 lands first. T30 adds no config keys. Defaults live in module attributes and can be overridden per call or per subscription.

**Test and validation commands.** Task 1 alone writes failing tests for S1–S11, and later tasks must not weaken them. Run these from the umbrella root:

```bash
bin/setup
set -a; . ./.env.worktree; set +a
mix test
```

Also run `mix compile --warnings-as-errors` and `mix format --check-formatted`. Never hard-code a port. The bus tests use the event bus that the test VM's booted `:alchemy_core` application already runs, with `plugins: []`. The plugin tests (S8/S9) boot a fresh peer through the existing `AlchemyCore.TestPluginStartup.with_peer/2,3`. Bus tests use `async: false`, and each one uses unique types, targets and subscription ids. They unsubscribe in `on_exit`. Telemetry handlers are attached with a unique id per test, filter on that test's subscription id, and are detached in `on_exit`. Synchronization uses `send`/`receive` barriers, never `Process.sleep`.

### 1. Envelope: `Alchemy.Event`

Define `Alchemy.Event` in `apps/alchemy_core/lib/alchemy/event.ex`. It sits next to `Alchemy.Plugin` because it is part of the public plugin contract. The struct fields are:

| Field | Set by | Rule |
|---|---|---|
| `id` | bus | `Ecto.UUID.generate/0` string. Caller-supplied → error `{:bus_assigned, :id}` |
| `type` | caller, required | an atom that is not `nil`, `true` or `false` |
| `schema_version` | caller, required | integer in `Alchemy.Event.supported_schema_versions/0`, which is `[1]` in v1 |
| `source` | caller, required | any term except `nil`, e.g. `{:session, id}`, `{:system, name}`, `{:plugin, id}` |
| `target` | caller | any term except `nil` (entity or system address) |
| `topic` | caller | an atom that is not `nil` |
| `correlation_id` | caller or bus | `nil` or a non-empty binary. Defaults to the event's own `id` |
| `causation_id` | caller or bus | `nil` or a non-empty binary. Defaults to `nil` |
| `seq` | bus | per-route logical sequence, stamped by the route worker. Caller-supplied → `{:bus_assigned, :seq}` |
| `timestamp` | bus | `DateTime.utc_now/0`. Caller-supplied → `{:bus_assigned, :timestamp}` |
| `payload` | caller | a map. Defaults to `%{}` |

Exactly one of `target` and `topic` must be set. Neither → `{:missing, :target_or_topic}`. Both → `{:conflict, [:target, :topic]}`.

`Alchemy.Event.new(attrs)` is pure. It takes a map or keyword list and returns `{:ok, %Alchemy.Event{}}` or `{:error, %Alchemy.Event.ValidationError{field: atom, reason: term}}`. The error is an exception struct, and its `message/1` names the field. Unknown keys → `{:unknown_field, key}`. A missing required field → `{:missing, field}`. An unknown version → `field: :schema_version, reason: {:unsupported, v}`. `Alchemy.Event.validate(%Alchemy.Event{})` re-checks a complete struct for later deserializers (#4/#22). Validation runs before routing, so an invalid envelope never reaches a route worker or a subscriber (S1/S2). The bus emits `[:alchemy, :event_bus, :event, :rejected]` for each rejection.

**Root defaults (S11).** When no handler context exists and the caller supplies neither ID, `correlation_id == id` and `causation_id == nil`. Outside a handler, a caller may supply either ID, for example a session continuing a conversation.

`schema_version` versions the envelope, not the payload. Payload shape is owned by the event `type`'s producer and handlers. When a payload changes incompatibly, use a new type atom or add a version key inside the payload. v1 accepts only `1`.

Rejected: a per-type payload schema registry. Nothing in #30 defines payload schemas, and plugins would need a second registration type. Rejected: string types. The bus is in-memory and filters are exact-match terms. #4 maps atoms to strings at its durable boundary. Rejected: letting callers set `id`/`timestamp` for replay. Replay rules belong to #22, and `validate/1` is the hook for them.

### 2. Per-route serial dispatch

`AlchemyCore.EventBus` becomes a `Supervisor` with the same module name, registered name and root child id. Its strategy is `:rest_for_one`, using the bus's default restart intensity. Children, in start order:

1. `AlchemyCore.EventBus.SubscriberSupervisor`: a `DynamicSupervisor` for async subscriber workers. Its children are `restart: :temporary`. The supervisor never restarts them; `Subscriptions` decides whether to restart a crashed worker (see 3).
2. `AlchemyCore.EventBus.Subscriptions`: a `GenServer` that owns the `:protected` named ETS table `AlchemyCore.EventBus.Subscriptions`, the subscription snapshot (see below), and the per-subscription crash budgets.
3. `AlchemyCore.EventBus.RouteSupervisor`: a `DynamicSupervisor` for route workers. Its children are `restart: :temporary`.

**Why `:rest_for_one`.** Each child depends only on the children before it. Route workers read the snapshot that `Subscriptions` owns, and `Subscriptions` starts workers under `SubscriberSupervisor`.

- If `Subscriptions` crashes, its ETS table goes with it. The bus restarts `Subscriptions` and every route worker, and in-flight callers get `{:error, {:route_down, reason}}`. The new `Subscriptions.init/1` first terminates every child that is still running under `SubscriberSupervisor`, then restores the plugin subscriptions (see 4).
- If `SubscriberSupervisor` crashes, everything restarts.
- If a route worker or a subscriber worker crashes, nothing else restarts.

Both dynamic supervisors have only `:temporary` children, so a crashing worker never counts against the restart intensity of either dynamic supervisor or of the bus. Only a bug in `Subscriptions` or in a `DynamicSupervisor` itself can reach the bus's intensity, and from there `AlchemyCore.Supervisor`'s.

Rejected: `:one_for_all`. A bug in a single route worker would then wipe every subscription and subscriber. Rejected: permanent subscriber workers under the default `DynamicSupervisor` intensity. One subscriber in a crash loop would exhaust that intensity and take the whole bus subtree down with it.

**Snapshot.** The ETS table holds exactly one object, `{:snapshot, %{version: n, sync: [...], async: [...]}}`. `sync` is pre-sorted by `{order, id}`. Every change builds a complete new snapshot in `Subscriptions` and publishes it with a single `:ets.insert/2`. The changes are subscribe, unsubscribe, plugin install and disabling a failed subscriber. Route workers read the snapshot with one `:ets.lookup/2` per event, so a dispatch sees either the whole old set or the whole new set, never a partial set. `Subscriptions` is the only writer, so writes are serialized. Subscriptions that are disabled or failed are left out of the published snapshot.

Rejected: one ETS row per subscription. A multi-row replace is not atomic for readers. Rejected: `:persistent_term`. Every update triggers a global GC scan, and runtime subscriptions (#31/#32) will change often.

**Routes.** An event's route is `{:target, target}` or `{:topic, topic}`. Each route has one `AlchemyCore.EventBus.Route` worker. The worker registers through the existing `AlchemyCore.Registry` (unique keys) under `{AlchemyCore.EventBus.Route, route}`, using a `:via` tuple. When two first submitters race, `DynamicSupervisor.start_child` returns `{:error, {:already_started, pid}}`, and that pid is used.

**Serial handling.** A route worker handles one message at a time. Each message is one event: stamp `seq` (starting at 1, incremented per event), run the sync chain, enqueue the event to matching async subscribers, then reply. Handling is serial because a `GenServer` processes its mailbox one message at a time. Per-submitter order holds for two reasons. `dispatch/2` blocks the submitter until its reply. `emit/1` uses `GenServer.cast`, and Erlang preserves order between any pair of processes. Topics are routes too, so topic events are also serialized per topic. Nothing gives a global order across routes.

**Public API in `AlchemyCore.EventBus`.**

- `dispatch(attrs, opts \\ [])`. Validate, look up or start the route worker, then `GenServer.call(pid, {:dispatch, event}, opts[:timeout] || 5_000)`. Returns:
  - `{:ok, %Alchemy.Event{}, results}`, where `results` is `[{subscription_id, value}]` from the sync handlers, in run order;
  - `{:error, %Alchemy.Event.ValidationError{}}`;
  - `{:error, %AlchemyCore.EventBus.HandlerError{}}`;
  - `{:error, :timeout}`, after which the event may still be handled;
  - `{:error, {:route_down, reason}}`;
  - `{:error, :nested_dispatch}` when called inside a handler context.
- `emit(attrs)`. Validate, apply causation propagation (see 5), and `GenServer.cast` the event to its route worker. Returns `{:ok, event}` or `{:error, %ValidationError{}}`. Sync handler failures for an emitted event have no caller, so they are reported through telemetry and Logger only. This is the only way to submit from inside a handler. A synchronous call from a route worker to its own route deadlocks. A synchronous call to another route can deadlock in a cycle.
- `subscribe(spec)` → `{:ok, id} | {:error, reason}`, and `unsubscribe(id)` → `:ok | {:error, :not_found | :plugin_owned}`. Runtime subscriptions are used by tests, and later by #31/#32.
- `install_plugin_handlers(registrations)` → `:ok | {:error, reason}`. See 4.
- `stop_route(route)` → `:ok`. It lets #32 end a route when it removes an entity.

**Sync handlers (S4/S5).** Sync subscriptions whose filter matches the event run inside the route worker. The order is ascending `{order, id}`: declared `order` first, then the subscription id in Erlang term order. This order does not depend on registration timing, plugin load order or ETS layout, so every run produces the same order.

Each call is wrapped in `try`/`catch` for `:error`, `:throw` and `:exit`. A handler may return:

- `:ok` or `{:ok, value}`, which records `:ok` or `value` in `results`;
- `{:error, reason}`, which is a failure;
- anything else, which is the failure `{:bad_return, other}`.

The first failure stops the chain. Later sync handlers do not run, async subscribers are not notified, and the worker replies `{:error, %HandlerError{subscription_id, owner, event_id, kind: :error | :raise | :throw | :exit, reason, stacktrace}}`. The worker itself never crashes on a handler failure. A failure also emits `[:alchemy, :event_bus, :handler, :failed]` and `Logger.warning`.

If the route worker still dies, the caller's `call` exit is caught and converted to `{:error, {:route_down, reason}}`. The next dispatch starts a fresh worker, and `seq` restarts at 1. `seq` is a logical order only within one worker's lifetime. Durable sequence belongs to #22.

**No idle shutdown in v1.** Route workers live until `stop_route/1` or a bus restart. An idle timeout races with a concurrent `emit` cast that is already on its way to the old pid, and that cast would be lost silently. The entity lifecycle in #32 will stop routes explicitly.

Rejected: dispatching sync handlers in the caller's process with a per-target lock. Waiting on the lock reorders events, and a crashed holder needs lock recovery. Rejected: a single bus `GenServer`. It serializes every target together, which breaks the per-target independence the architecture asks for. Rejected: the `:pg`/`Phoenix.PubSub` fan-out. It gives no per-target serial handling or ordered sync chain, and it adds a dependency.

### 3. Async subscribers and overflow policy

Each async subscription gets one `AlchemyCore.EventBus.Subscriber` worker under `SubscriberSupervisor`, started with `restart: :temporary`.

**Incarnations.** Every worker start creates a new incarnation. `Subscriptions` creates a fresh `ref` (`make_ref/0`) and a fresh 1-slot `:atomics` counter, which starts at 0, for every worker it starts: the first start, each restart after a crash, and each plugin re-install. A counter or `ref` is never shared by two incarnations. The counter holds the number of events queued for that incarnation plus the one in progress. The snapshot entry holds the current incarnation's `ref` and counter. The worker's start arguments are the subscription, its `ref` and its counter.

The worker registers itself through `AlchemyCore.Registry` with a `:via` name under the key `{AlchemyCore.EventBus.Subscriber, ref}`. Its `init/1` just stores its arguments and returns. The counter is already fresh, so `init/1` does not touch it, and it never calls `Subscriptions`. That rules out a deadlock, because `Subscriptions` can call `DynamicSupervisor.start_child/2` from its own `init/1` or from a `handle_call` while the worker's `init/1` finishes on its own. The snapshot holds no pid. Route workers resolve the worker with `Registry.lookup(AlchemyCore.Registry, {Subscriber, ref})` each time they enqueue. A dead worker's registry entry is removed automatically when it exits. A restarted worker registers under its new incarnation's `ref`, and `Subscriptions` publishes that `ref` in the next snapshot. The new pid is therefore picked up without anyone calling back into `Subscriptions`.

**Lookup-to-send race.** A route worker reads a snapshot entry, resolves the pid, increments that entry's counter, and sends. If the worker dies at any point in that sequence, the increment and the message both belong to the dead incarnation. Its counter is discarded with it, and the message to a dead pid is lost, just as events already queued in a crashed worker are lost.

The new incarnation's counter is never touched by a stale entry, so a leaked increment can never make a healthy worker look full. Between the crash and the new snapshot, routes still hold the old `ref`. Its registry lookup finds nothing, so those events are dropped with `reason: :unavailable`.

Rejected: keeping the `ref` and counter across restarts and resetting the counter in `init/1`. A route could resolve the old pid, the old worker could die, the new `init/1` could reset the counter, and then the route would increment that counter and send to the dead pid. That count would never be decremented, so the worker would be permanently short of capacity, and with a small `queue_limit` every later event would be dropped as `:full`. Rejected: keying counters by pid in a shared table. A dead pid's counter would then have to be cleaned up on every crash.

**Enqueue.** The route worker enqueues after the sync chain succeeds. If no worker is registered under the `ref`, because it is restarting or being replaced, the event is dropped and the `:dropped` telemetry event fires with `reason: :unavailable`. Otherwise the route worker calls `:atomics.add_get(ref, 1, 1)`. If the result is `<= queue_limit`, it sends `{:event, event}` to the worker. Otherwise it decrements the counter back and drops the event. The worker decrements the counter after each event, whether the handler succeeded or failed. The mailbox therefore holds at most `queue_limit - 1` events while one is being handled, and never more than `queue_limit` (S7).

**Overflow policy: drop the newest and emit a metric.** The event that would exceed the bound is dropped. The bus emits `[:alchemy, :event_bus, :subscriber, :dropped]` with measurements `%{count: 1, queue_len: n}` and metadata `%{subscription_id, owner, event_id, type, limit, reason: :full | :unavailable}`. Dispatch still succeeds, because async subscribers are best effort and a slow subscriber must not change a command's result. Drops are not logged one by one, because logging every drop would produce unbounded log volume.

`queue_limit` defaults to `1_000`. It can be set per subscription, and plugins set it with the `queue_limit` metadata key. Async delivery is in-memory and best effort only. Nothing in this task uses a durable queue. #4 is the durable path.

**Failure isolation (S6).** The subscriber worker runs the handler inside the same `try`/`catch`. On failure it emits `[:alchemy, :event_bus, :subscriber, :failed]` with `%{count: 1}` and metadata `%{subscription_id, owner, event_id, type, kind, reason}`, and calls `Logger.error`. Then it continues with the next event. A raising subscriber therefore does not restart, does not affect other subscribers' workers, and does not affect the route worker.

**Crash containment.** A worker can still die abnormally, for example from a kill signal, a linked exit or a bug in the worker itself. Containment works like this:

- `Subscriptions` monitors every subscriber worker it starts. It gets the pid when `start_child/2` returns.
- On a `:DOWN` with reason `:normal` or `:shutdown`, `Subscriptions` does nothing, because it stopped that worker itself.
- On any other reason, it records the crash time in that subscription's crash budget: at most `3` restarts within `5_000` ms, set as module attributes. While the subscription is within budget, `Subscriptions` restarts the worker from `handle_info` as a new incarnation, with a fresh `ref` and a fresh counter. Once `start_child/2` returns, it publishes the new `ref` and counter in one snapshot update. The old mailbox died with the old process, and the old counter is dropped.
- Once the budget is exceeded, the subscription is marked `:failed` and no worker is started. A new snapshot without it is published. `Subscriptions` emits `[:alchemy, :event_bus, :subscriber, :disabled]` with metadata `%{subscription_id, owner, crashes, reason}` and calls `Logger.error`.

A disabled plugin subscription stays disabled until the next `install_plugin_handlers/1`, or until the bus restarts. A disabled runtime subscription stays disabled until its owner unsubscribes and subscribes again.

Escalation stops at the subscription. Subscriber workers are `:temporary`, so no supervisor counts their restarts, and a crash loop cannot reach the restart intensity of the bus or of `AlchemyCore.Supervisor`.

Rejected: rejecting dispatch at the bound. That couples a command's success to the slowest best-effort side effect. Rejected: dropping the oldest event. Erlang mailboxes cannot drop the oldest message, so this would need a second queue in the worker state. Rejected: `GenStage`/`Broadway`. Demand-driven back-pressure is the opposite of best effort, and both are new dependencies. Rejected: a `Task.Supervisor` task per event. A task per event loses per-subscriber ordering and gives no bound per subscriber.

### 4. Plugin subscriptions: `:event_handlers` registrations

Use the existing `%Alchemy.Plugin.Registration{type: :event_handlers}`. `manifest.ex` does not change. `module` is the handler, and it must implement the new behaviour `Alchemy.EventHandler`, whose single callback is `handle_event(Alchemy.Event.t(), config :: term) :: :ok | {:ok, term} | {:error, term}`. `metadata` must be a map. These keys are read; other keys, such as `AllTypes`' `:subscriptions`, are ignored:

| Key | Required | Rule |
|---|---|---|
| `filter` | yes | `:all`, or a map with any of `:type`, `:topic`, `:target`. A present key matches by exact equality, and an absent key matches anything. An empty map is rejected. |
| `mode` | yes | `:sync` or `:async` |
| `order` | no | integer, default `0`. Used only by `:sync` |
| `exclusive` | no | any term except `nil`. It names a handler slot that only one plugin may fill, for example the one domain resolver for a command type |
| `queue_limit` | no | positive integer. Used only by `:async`. Default `1_000` |
| `config` | no | term passed as the second argument of `handle_event/2`. Default `nil` |

A plugin subscription's id is `{:plugin, owner, key}`. Runtime `subscribe/1` rejects ids of that shape.

**Collision rules.** Subscriptions with the same filter never collide. Filters live in `metadata`, so two plugins may both declare `filter: %{type: :say}`, and both run. Exclusivity must be declared explicitly. A new loader pass, `reject_duplicate_exclusive_keys`, runs after `reject_duplicate_keys`. When two `:event_handlers` registrations share a non-nil `exclusive` term, the pass returns `%PluginLoader.Error{reason: {:duplicate_exclusive_key, :event_handlers}, plugins: [first_owner, second_owner], key: exclusive}`. A new `message/1` clause names both plugins and the key (S9).

T2's registry-identity rule for `{type, key}` is kept unchanged. The registration `key` is the handler's name in `PluginRegistry` and part of its subscription id. It is not a filter, so two plugins that pick the same `key` still fail with T2's `{:duplicate_key, :event_handlers}`. Docs recommend plugin-namespaced keys such as `{:my_plugin, :on_say}`. Exclusive conflicts are also checked by runtime `subscribe/1`, which returns `{:error, {:exclusive_conflict, key}}`.

**Validation at startup.** `validate_registration/3` in the loader gains an `:event_handlers` clause. It calls `AlchemyCore.EventBus.Subscription.validate_registration/1`, the same validator `subscribe/1` uses. The clause checks the metadata table above, and it checks that `Code.ensure_loaded(module)` succeeds and that the module exports `handle_event/2`. Failures return `{:invalid_event_handler, field_or_reason}` naming the plugin, so invalid registrations stop startup before the listener.

`AllTypes` stays valid. `:all` is a legal filter, and Task 1 adds a no-op `handle_event/2` to the fixture. That adds a function and weakens no assertion.

**Installation.** `PluginSupervisor.init/1` already inserts the snapshot into its ETS table. After that it calls `AlchemyCore.EventBus.install_plugin_handlers/1` with the `:event_handlers` registrations. If that returns `{:error, _}`, it exits `{:shutdown, error}` exactly as it does for a loader error.

`install_plugin_handlers/1` is a call to `Subscriptions` that replaces every subscription whose owner is non-nil. Calling it again with the same registrations gives the same result, so it is safe if `PluginSupervisor` restarts. Inside that one call it does these steps in order:

1. Validate the whole new set. On any error, return it with nothing changed.
2. Give every new async subscription a fresh `ref` and counter, and start its worker. The new `ref`s keep the new workers' registry names from clashing with the old ones.
3. Publish the new snapshot with a single `:ets.insert/2`.
4. Stop the old plugin workers with `DynamicSupervisor.terminate_child/2`. Their monitors see `:shutdown`, which is not counted as a crash.

Readers never see a partial set. An old worker that is stopped in step 4 may still hold queued events, and those are lost. That is consistent with best-effort delivery, and it is documented. If a worker fails to start in step 2, the call stops the workers it started, publishes nothing, and returns the error.

If `Subscriptions` restarts after boot, its `init/1` terminates any leftover subscriber workers. It then restores plugin subscriptions from the plugin registry, publishing a new snapshot with a single insert. It uses the new `AlchemyCore.PluginRegistry.all(type)` / `all(type, table)`, built on `:ets.match_object`, which returns `[]` when the table is absent. Runtime subscriptions do not survive a bus restart, and their owners re-subscribe. This is documented.

Rejected: a new `Manifest` field such as `subscriptions:`. It conflicts with T33's concurrent `manifest.ex` edit, and the `:event_handlers` registration type already exists for this purpose. Rejected: keying `:event_handlers` per owner in the loader, so the same key in two plugins is allowed. `PluginRegistry`'s `:set` keyed by `{type, key}` would then overwrite one entry with the other, and `fetch/2` would become ambiguous. Changing that shape breaks T2's S4/S6 contracts. Rejected: the bus reading `PluginRegistry` on every dispatch. Subscriptions need runtime state (`ref`, counter, crash budget) that the plugin registry does not hold.

### 5. Causation propagation

The handler context is the process-dictionary key `:"$alchemy_event"`. The shared invoker, `AlchemyCore.EventBus.Subscription.invoke/2`, sets it to the event being handled immediately before it calls a handler, and deletes it in an `after` block. It does this in both the route worker (sync) and the subscriber worker (async).

`emit/1`, and `dispatch/2` before it rejects the call, read the context. When a context event `E` exists, `emit/1` sets `correlation_id: E.correlation_id` and `causation_id: E.id` before it calls `Alchemy.Event.new/1`. Supplying either ID inside a handler context is a validation error `{:set_by_bus, field}`, so a handler cannot break the chain by accident.

A handler that spawns its own processes loses the context. Docs tell it to read `AlchemyCore.EventBus.current_event/0` and pass the IDs explicitly. The S10 fixture emits from a sync handler.

Rejected: passing a context argument to every emit. It is easy to forget and changes every handler's call site. Rejected: `Logger.metadata`. It is the wrong owner, and `Logger` can reset it.

### Invariants

- Validation happens before routing. An invalid envelope is never delivered.
- There is one worker per route. It handles events serially in mailbox order, and each submitter's order is preserved.
- The sync chain order is `{order, id}`. The first failure stops the chain and is returned to `dispatch/2`, and async subscribers are not notified.
- Each async subscriber has at most `queue_limit` in-flight events. Beyond that, the newest event is dropped with a telemetry event, and dispatch does not fail.
- A handler exception never kills a route worker, a subscriber worker or the bus.
- A subscriber in a crash loop is disabled once it has used its own budget (3 restarts in 5 s). Subscriber and route workers are `:temporary`, so their crashes never count against any supervisor's restart intensity.
- Every subscriber worker incarnation has its own fresh `ref` and counter. A stale snapshot entry can only change a dead incarnation's counter.
- Subscriber `init/1` never calls `Subscriptions`. `Subscriptions` is the only writer of the ETS table and publishes one complete snapshot per change, so readers see an old set or a new set, never a partial one.
- Every emitted event inherits `correlation_id` from its causing event and gets `causation_id` = that event's `id`. A root event has `correlation_id = id` and `causation_id = nil`.
- The root child list and `manifest.ex` are unchanged.

### Risks

- **Dispatch scans subscriptions.** Each dispatch filters the full subscription table. That is fine for v1 counts. If profiling shows a cost, index by `type` later.
- **Route workers can grow.** Without idle shutdown, the number of route workers grows with the number of distinct targets until #32 calls `stop_route/1`.
- **Timeouts.** A `dispatch/2` timeout does not cancel the event. Callers must treat `{:error, :timeout}` as unknown outcome.
- **T2 key rule.** Same-named `:event_handlers` keys from different plugins still fail startup under T2's rule. The brief asked that only exclusive keys fail. This is the one deliberate deviation, and it is recorded as an open decision for the controller.

## Waves

Six sequential waves. Wave 1 writes the red tests. Each later wave builds on files from the previous one, so no two tasks run in parallel on shared files. Waves 2–4 are layered (envelope → subscription runtime → routing). Wave 5 integrates the plugin loader, and wave 6 documents the final API.

### Task 1. Write failing event-bus scenarios and fixtures
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/event_envelope_validation_test.exs, apps/alchemy_core/test/event_bus_ordering_test.exs, apps/alchemy_core/test/event_bus_sync_handlers_test.exs, apps/alchemy_core/test/event_bus_async_subscribers_test.exs, apps/alchemy_core/test/event_bus_queue_overflow_test.exs, apps/alchemy_core/test/plugin_event_subscription_test.exs, apps/alchemy_core/test/event_correlation_causation_test.exs, apps/alchemy_core/test/event_bus_snapshot_test.exs, apps/alchemy_core/test/support/fixture_plugins.ex, apps/alchemy_core/test/support/event_bus_helpers.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11

Write the tests against the API frozen in Global constraints. Use `apply/3` or module attributes wherever a direct call would fail compilation before the modules exist, as the T2 tests did. A missing module must show up as a failing test, not a compile error. Every test file is `async: false`. Each test generates unique type atoms, targets and subscription ids, and cleans up in `on_exit` with `unsubscribe/1` and `:telemetry.detach/1`. Put shared helpers in `test/support/event_bus_helpers.ex`: a unique-name generator, a telemetry attach-and-forward helper, and a blocking handler factory that takes a release barrier.

- **S1/S2.** Subscribe one sync and one async catch-all handler for the test's unique target and type. Each handler sends to the test pid. Then call `dispatch/1` with envelopes that:
  - lack `type`;
  - lack both `target` and `topic`;
  - set both `target` and `topic`;
  - declare `schema_version: 999`.
  
  Assert `{:error, %Alchemy.Event.ValidationError{field: ...}}` with the right field. Assert `refute_receive` for both handlers. Also assert the same rejections from `Alchemy.Event.new/1`.
- **S3.** Ten processes each `dispatch/1` 100 events to one target. Each payload carries `{submitter, n}`. The sync handler records each event through `send(test, {:seen, submitter, n})` and guards overlap with `:atomics.add_get` and `:atomics.sub`, raising if the counter is ever greater than 1. Assert 1,000 `:seen` messages, a strictly increasing `n` for each submitter, and that no overlap was ever recorded. Also assert that the `seq` values the handler saw are `1..1000` in observed order.
- **S4.** Subscribe two sync handlers for one type with `order: 20` (first) and `order: 10`. Over 50 trials, dispatch while 50 busy-looping processes add scheduling pressure. Each trial's ordered log equals `[order 10, order 20]`. The `results` list is in the same order.
- **S5.** In one test, the first handler returns `{:error, :boom}`. In another, the second handler raises. Assert `{:error, %AlchemyCore.EventBus.HandlerError{}}` with the failing subscription id and the reason or kind. When the first handler fails, assert that the second did not run and that a matching async subscriber was not notified.
- **S6.** Two async subscribers on one type: one raises on every event, the other forwards to the test. Assert a `[:alchemy, :event_bus, :subscriber, :failed]` telemetry event whose metadata names the raising subscription. Assert the healthy subscriber received the event. Then dispatch a second event of a different type to a new healthy subscriber and assert it is delivered. Also assert that the raising subscriber's worker pid, reported from inside its handler, is unchanged across two failures.
- **S6, crash loop.** This is a supporting test in the same file, `event_bus_async_subscribers_test.exs`. Subscribe a "killer" async subscriber whose handler reports `self()` to the test and then calls `Process.exit(self(), :kill)`, which cannot be caught. Also subscribe a healthy async subscriber on the same type.
  - Record the pids of `AlchemyCore.EventBus`, `AlchemyCore.EventBus.Subscriptions`, `AlchemyCore.EventBus.SubscriberSupervisor` and `AlchemyCore.Supervisor`.
  - Dispatch events one at a time. Wait for each killer report before sending the next event.
  - Assert the killer runs in 4 distinct pids: the original worker plus 3 restarts. Then a `[:alchemy, :event_bus, :subscriber, :disabled]` telemetry event fires, naming the subscription.
  - After that, dispatch further events. Assert the killer never runs again and that the healthy subscriber still receives every event.
  - Assert all four recorded pids are unchanged and alive.
  - Assert that no child of `SubscriberSupervisor` is registered under the killer's subscription.
- **S7, incarnation race.** This is a supporting test in `event_bus_async_subscribers_test.exs`, and it drives the lookup-to-send race step by step.
  1. Subscribe an async subscriber with `queue_limit: 2`. Its handler forwards `{:got, n}` to the test. If the payload says `kill`, it instead reports `self()` and calls `Process.exit(self(), :kill)`.
  2. Read the old snapshot entry with `Subscriptions.match/1`, and resolve the old pid with `Subscriber.resolve/1`.
  3. Dispatch a `kill` event. Wait until a new snapshot shows a different `ref` and a different counter for that subscription, and until `Subscriber.resolve/1` returns a live pid that differs from the old one.
  4. Simulate stale routes: call `Subscriber.deliver(old_entry, old_pid, event)` five times. That is more than `queue_limit`.
  5. Assert that the old counter's value has no effect on the new one: the new counter still reads 0.
  6. Dispatch 2 normal events, one at a time, waiting for each `{:got, n}` before the next. Assert both arrive and that no `:dropped` event with `reason: :full` fires for them.
  7. Run steps 2–6 a second time. This proves the bound is still enforced on the new incarnation and never leaks across a restart. The test stays within the crash budget of 3.
- **S7.** Subscribe async with `queue_limit: 5`. The handler sends `{:blocked, self()}` and waits for `:release`. Dispatch one event and receive `:blocked` to get the worker pid. Then dispatch 30 more events, checking `Process.info(pid, :message_queue_len) <= 5` after each one. Assert exactly 26 `:dropped` telemetry events with `reason: :full`, because the bound counts the one in progress. Release the worker and assert exactly 5 events were handled in total.
- **S8.** This runs in the peer through `TestPluginStartup.with_peer/2`. Fixture plugins `:event_a` and `:event_b` each declare a sync `:event_handlers` registration. `event_a` uses key `{:event_a, :listener}` and filter `%{type: :fixture_a_event}`. `event_b` uses filter `%{type: :fixture_b_event}`. Each handler returns `{:ok, plugin_id}`. In the peer, `dispatch/1` an `:fixture_a_event` and assert `results == [{{:plugin, :event_a, {:event_a, :listener}}, :event_a}]`. Add a non-scenario case: fixtures `:same_filter_a` and `:same_filter_b` declare identical non-exclusive filters with distinct keys. Assert that boot succeeds and that both run in `{order, id}` order.
- **S9.** Fixtures `:exclusive_a` and `:exclusive_b` declare distinct keys with the same `exclusive: :fixture_resolver`. `PluginLoader.load/1` returns an error with `reason: {:duplicate_exclusive_key, :event_handlers}`, sorted plugins `[:exclusive_a, :exclusive_b]`, and `key: :fixture_resolver`. Peer boot fails with an `inspect` that names all three, and the listener stays `nil`.
- **S10.** A sync handler on type X calls `AlchemyCore.EventBus.emit/1` for type Y to another target. A sync handler on Y forwards the event it receives. Assert the Y event's `correlation_id == x.correlation_id` and `causation_id == x.id`. Also assert that emitting with an explicit `causation_id` inside a handler returns `{:set_by_bus, :causation_id}`.
- **S11.** Dispatch a root event with no IDs. The returned event has `correlation_id == id` and `causation_id == nil`. `Alchemy.Event.new/1` gives the same result.

- **Snapshot replacement.** This is a supporting test for the atomic-snapshot invariant, in `event_bus_snapshot_test.exs`. It runs in the main VM, which has no plugin subscriptions. Build two sets of in-memory `:event_handlers` registrations with `TestFixtures.registration/5`. Set A has two sync handlers, `{:snap, :a1}` and `{:snap, :a2}`. Set B has `{:snap, :b1}` and `{:snap, :b2}`. Every handler matches one unique type and returns `{:ok, its_key}`.
  - One process alternates `install_plugin_handlers(A)` and `install_plugin_handlers(B)` 200 times.
  - At the same time, a second process dispatches the type 500 times.
  - Every `results` list's ids must be exactly `[{:plugin, owner, {:snap, :a1}}, {:plugin, owner, {:snap, :a2}}]` or the B equivalent. A partial or mixed list fails the test.
  - Also add an async variant in which A and B each hold one async subscriber. Assert that no event is ever delivered to both an A worker and a B worker.
  - `on_exit` calls `install_plugin_handlers([])`.

In `fixture_plugins.ex`, add the new fixtures to `@modules`. Add a fixture handler module that implements `handle_event/2`, and add a no-op `handle_event/2` to `AllTypes`. Do not change existing fixture registrations or metadata. After this task the new files are red and every existing test is still green.

### Task 2. Define the event envelope and handler behaviour
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy/event.ex, apps/alchemy_core/lib/alchemy/event_handler.ex
**Covers:** S1, S2, S11

Implement `Alchemy.Event` exactly as in decision 1: the struct, `new/1`, `validate/1`, `supported_schema_versions/0` returning `[1]`, and the nested `Alchemy.Event.ValidationError` exception. Generate IDs with `Ecto.UUID.generate/0`. Apply the root defaults `correlation_id = id` and `causation_id = nil`. `new/1` does not know about handler context. The bus adds context IDs to the attrs before it calls `new/1`. Implement the `Alchemy.EventHandler` behaviour with its one `handle_event/2` callback and document the return contract.

The `Alchemy.Event.new/1` assertions in S1, S2 and S11 pass after this task. Their `dispatch` assertions stay red until Task 4. Run `mix compile --warnings-as-errors`.

### Task 3. Build the subscription table and async subscriber workers
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2
**Files:** apps/alchemy_core/mix.exs, apps/alchemy_core/lib/alchemy_core/event_bus/subscription.ex, apps/alchemy_core/lib/alchemy_core/event_bus/subscriptions.ex, apps/alchemy_core/lib/alchemy_core/event_bus/subscriber.ex, apps/alchemy_core/lib/alchemy_core/event_bus/handler_error.ex
**Covers:** S5, S6, S7, S10

1. In `mix.exs`, add only `{:telemetry, "~> 1.3"}` to `deps`. Do not touch any other line, because T33 edits this file too.
2. `Subscription`: the struct `id, owner, filter, mode, order, handler, config, queue_limit, exclusive, ref, counter, status`. `ref` and `counter` belong to the current worker incarnation, and both are replaced on every worker start. `ref` is used for that worker's registry name. `status` is `:active` or `:failed`. The struct holds no pid. Add:
   - `new/1`, which validates a runtime spec. `handler` is a module implementing `Alchemy.EventHandler` or a 1-arity function, and functions are allowed only at runtime.
   - `validate_registration/1` and `from_registration/1`, with the metadata rules of decision 4. These return tagged errors for the loader.
   - `matches?/2`.
   - `sort_sync/1`, which sorts by `{order, id}`.
   - `invoke/2`. It sets and clears the `:"$alchemy_event"` context, wraps the call in `try`/`catch` for error, throw and exit, and normalizes the return to `{:ok, value}` or `{:error, %HandlerError{}}`.
3. `HandlerError`: an exception struct with `subscription_id, owner, event_id, kind, reason, stacktrace` and a readable `message/1`.
4. `Subscriptions`: a `GenServer` that owns the `:protected` named ETS table, which holds the single `{:snapshot, ...}` object from decision 2.
   - It serializes `subscribe`, `unsubscribe` and `install_plugin_handlers`. Install follows the four ordered steps in decision 4. It enforces unique ids, rejects the reserved `{:plugin, _, _}` shape for runtime ids, and checks exclusive conflicts.
   - Every change builds a full new snapshot and publishes it with one `:ets.insert/2`.
   - It starts each subscriber worker under `SubscriberSupervisor` with `restart: :temporary`, passing the subscription and a fresh `ref` and `:atomics` counter for this incarnation. It monitors the worker and applies the crash budget from decision 3 in `handle_info({:DOWN, ...})`. While within budget, it restarts the worker as a new incarnation with a fresh `ref` and counter, then publishes them in one snapshot update. Over budget, it marks the subscription `:failed` and stops. Specifically, mark the subscription `:failed`, republish the snapshot, and emit `:disabled` telemetry and `Logger.error`.
   - Its `init/1` terminates any leftover `SubscriberSupervisor` children. It then restores plugin subscriptions from `PluginRegistry.all(:event_handlers)` when Task 5's function exists. Until then, guard that call with `function_exported?/3`, and remove the guard in Task 5.
   - Add a `match/1` read function that reads the snapshot with one `:ets.lookup/2`. Route workers call it directly, without a call to `Subscriptions`.
5. `Subscriber`: the async worker. It is registered through `AlchemyCore.Registry` with a `:via` name under `{AlchemyCore.EventBus.Subscriber, ref}`, and it implements the `:atomics` bound of decision 3.
   - Its `init/1` only stores its arguments, and it never resets or shares a counter. It must never call `Subscriptions`, because `Subscriptions` may be inside `start_child/2` waiting for that `init/1` to return.
   - On a handler failure it emits `:failed` telemetry and calls `Logger.error`. It decrements the counter after every event.
   - Also add an `enqueue/2` helper for route workers. It takes the snapshot entry and the event, and it is built from two public steps so tests can drive the race:
     - `resolve(entry)` → `{:ok, pid} | :error`, using `Registry.lookup/2`;
     - `deliver(entry, pid, event)`, which does the bounded increment against that entry's counter, then sends.
     
     It emits `:dropped` telemetry with `reason: :full` or `reason: :unavailable`.

S5–S7 and S10 stay red until Task 4 wires dispatch. Run `mix compile --warnings-as-errors` and `mix format`.

### Task 4. Implement route workers and the bus API
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 1, 2, 3
**Files:** apps/alchemy_core/lib/alchemy_core/event_bus.ex, apps/alchemy_core/lib/alchemy_core/event_bus/route.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S10, S11

Replace the placeholder with the `:rest_for_one` `Supervisor` of decision 2. Its children, in order, are `SubscriberSupervisor`, `Subscriptions` and `RouteSupervisor`, and both dynamic supervisors have only `:temporary` children. Keep the module name, the registered name and the child id, and do not edit `application.ex`. Replace the placeholder moduledoc in `event_bus.ex` with one that documents the API, the guarantees and the supervision policy. That moduledoc edit belongs to this task, not Task 6.

`Route` is a `GenServer` registered through `AlchemyCore.Registry` with the key `{AlchemyCore.EventBus.Route, route}`. It does the following:

- stamps `seq`;
- runs `Subscriptions.match/1`, then the sync chain via `Subscription.invoke/2`, stopping at the first failure;
- calls `Subscriber.enqueue/2` for async matches only after the sync chain succeeds;
- replies to `{:dispatch, event}` calls and handles `{:emit, event}` casts on the same code path;
- reports handler failures with `[:alchemy, :event_bus, :handler, :failed]` telemetry and `Logger.warning`.

Implement the `EventBus` public functions exactly as listed: `dispatch/1,2`, `emit/1`, `subscribe/1`, `unsubscribe/1`, `install_plugin_handlers/1`, `stop_route/1` and `current_event/0`. Include the `:rejected` telemetry, the `:nested_dispatch` guard, context propagation with the `{:set_by_bus, field}` check, the `already_started` race handling, and the conversion of exits to `{:error, :timeout}` or `{:error, {:route_down, reason}}`.

Run the S1–S7, S10 and S11 test files and `event_bus_snapshot_test.exs`. Then run each concurrency file 20 times: S3, S4, S6 (including the crash-loop test), S7 and the snapshot test, with `mix test <file> --repeat-until-failure 20`. Then run the full suite. `supervision_order_test.exs` and the release smoke test must stay green.

### Task 5. Install plugin event handlers at startup
**Role:** dev
**Tier:** pool
**Wave:** 5
**Depends on:** 1, 3, 4
**Files:** apps/alchemy_core/lib/alchemy_core/plugin_loader.ex, apps/alchemy_core/lib/alchemy_core/plugin_supervisor.ex, apps/alchemy_core/lib/alchemy_core/plugin_registry.ex, apps/alchemy_core/lib/alchemy_core/event_bus/subscriptions.ex, apps/alchemy_core/lib/alchemy/plugin/registration.ex, apps/alchemy_core/lib/alchemy/plugin.ex
**Covers:** S8, S9

**Loader.** Add the `:event_handlers` clause to `validate_registration/3`, delegating to `Subscription.validate_registration/1` and returning `{:invalid_event_handler, detail}`. Add the `reject_duplicate_exclusive_keys/1` pass after `reject_duplicate_keys/1`. Add `PluginLoader.Error.message/1` clauses for both new reasons. They must name the plugins and the key. Leave every existing T2 check and message unchanged.

**`PluginRegistry`.** Add `all/1` and `all/2`, which return `[]` for a missing table and never raise.

**`PluginSupervisor`.** After the ETS install, call `EventBus.install_plugin_handlers/1` with the `:event_handlers` registrations. On an error, exit `{:shutdown, error}`. The root child order and the empty-list boot stay unchanged.

**`Subscriptions`.** Remove the Task 3 `function_exported?/3` guard.

**Docs.** In `Registration` and `Alchemy.Plugin`, update the moduledocs. `:event_handlers` metadata is now executed by the bus. Document the metadata keys, the `{:plugin, owner, key}` subscription id, and the exclusive rule. Do not change `contract_version`. No released plugin depends on the old non-executed metadata.

Run the S8/S9 file, all T2 `plugin_*` tests (especially `plugin_registries_test.exs`, which asserts `AllTypes`' metadata), and the full suite. Also run `mix compile --warnings-as-errors`.

### Task 6. Document the event bus
**Role:** tech-writer
**Tier:** pool
**Wave:** 6
**Depends on:** 2, 3, 4, 5
**Files:** README.md
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11

Add an "Event bus" section to `README.md`. In the README's own startup list, update the placeholder note so it no longer lists #30. This task edits only `README.md`. Task 4 owns the `AlchemyCore.EventBus` moduledoc. The section covers:

- the envelope fields and which are bus-assigned;
- `schema_version` 1;
- validation errors;
- root `correlation_id`/`causation_id` defaults, and propagation through `emit/1`;
- `dispatch/2` vs `emit/1`, and why handlers must use `emit/1`;
- per-route ordering guarantees and their limits: no global order, and `seq` is per worker lifetime;
- sync handler order `{order, id}`, and the fail-fast error returned to the caller;
- async best-effort delivery, the drop-newest overflow policy and the default `queue_limit`;
- the five telemetry event names with their metadata: `event.rejected`, `handler.failed`, `subscriber.failed`, `subscriber.dropped` and `subscriber.disabled`;
- the subscriber crash budget and how a disabled subscription is re-enabled;
- that the bus is in-memory and not an event store (#22), and that #4 is the durable path;
- a plugin manifest example with an `:event_handlers` registration and its metadata keys, the plugin-namespaced key convention, and the `exclusive` rule.

Keep it consistent with the code's moduledocs. Then run `mix test` once from the umbrella root to confirm the final tree is green.
