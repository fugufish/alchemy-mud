# Plan: Entity root integration and failure contract
**Status:** Draft
**Task:** T32 Entity root integration and failure contract (#32)
**PRD:** GitHub issue #32@5792ec2

## Global constraints

Sources: the acceptance criteria of issue #32, the "Events, ECS, and game tick" and "Supervision and failure boundaries" sections of the architecture comment on #28, and the approved `qa-plan.md` @ `6770e90`. That plan defines S1–S6. S1–S5 are automated. S6 is a manual review of the documented contract against #21's needs. Nothing is user-facing.

**No setup assets.** Beyond the existing `bin/setup`, this task needs no database seeding, migrations, accounts, flags, config keys or external services. Entities are in-memory processes. Persisting or recovering entity state belongs to #21/#22, container semantics to #21/#23, and plugin-defined entity types to #24.

Verified on this worktree (branch @ `663c9c8`, which includes origin/main with T3's listener):

- `AlchemyCore.EntitySupervisor` is a placeholder `Supervisor` with no children. It is the seventh root child, after `AlchemyCore.EventBus` and `AlchemyCore.TickScheduler`, and before `PluginSupervisor`, `ConnectionSupervisor` and `TcpListener`. The root is `:one_for_one`.
- `AlchemyCore.Registries` runs `AlchemyCore.Registry`, a unique-key `Registry`. The bus's route workers register there under `{AlchemyCore.EventBus.Route, route}`, and T3's ThousandIsland adapter under `{AlchemyCore.Transport.ThousandIsland, ref}`. Entity keys below use their own module prefixes, so they cannot collide.
- `Registry` (Elixir 1.20.5) removes a dead process's entry asynchronously, so `Registry.lookup/2` can briefly return a dead pid. `Registry.register/3` on a unique key replaces an entry whose pid is no longer alive.
- **A `:via` Registry name is registered before `init/1` runs.** The reviewer confirmed this with a probe. Registry presence of a `:via`-named process therefore does not mean it is ready.
- `AlchemyCore.EventBus` routes each event to `{:target, target}` or `{:topic, topic}`. It runs one `Route` worker per route. The worker stamps `seq`, runs the matching sync subscriptions in `{order, id}` order and then enqueues the event to the async subscribers. `Subscription.invoke/2` sets the handler context under `Subscription.context_key/0`, which `EventBus.current_event/0` reads.
- `Alchemy.Event.target` accepts any non-nil term. The existing bus tests use `make_ref()` targets, so a reserved `{:entity, id}` target shape does not collide with them.
- `AlchemyCore.TcpListener` (T3) is a `Supervisor`, registered under its module name. It has exactly one child, the transport adapter's listener (ThousandIsland by default), and `TcpListener.port/1` reads it with `Supervisor.which_children/1`.
- `TickScheduler` is registered under its module name. `:telemetry` is a direct dependency of core. Elixir is 1.20.5 on OTP 29, so `Supervisor` supports `significant` children and `auto_shutdown`.

Everything else in this section is design for this task, not existing behaviour.

**Coordination.** T31 owns `tick_scheduler.ex` and runs in parallel. No task here edits it. **`application.ex` is not changed.** `AlchemyCore.EntitySupervisor` keeps its module name, registered name, child id and position. Only its own `child_spec`/`init` changes, from a `Supervisor` to a `DynamicSupervisor`, and its child type stays `:supervisor`. `supervision_order_test.exs` must stay green unchanged. T3's `tcp_listener.ex` is not edited.

**Test and validation commands.** Task 1 alone writes the failing tests for S1–S5. Later tasks must not weaken them. Run from the umbrella root. This is the workflow `test_command` in `.maestro/config.yml`:

```bash
bin/setup
set -a; [ -f .env.worktree ] && . ./.env.worktree; set +a
mix test
```

Also run `mix compile --warnings-as-errors` and `mix format --check-formatted`. Never hard-code a port. Entity tests use the core tree that the test VM already booted, and each test:

- is `async: false`;
- uses a unique entity ID and detaches in `on_exit`;
- attaches telemetry handlers with unique IDs, filtered on that test's entity ID;
- synchronizes with `send`/`receive` barriers and monitors, never `Process.sleep`.

### 1. Entity behaviour and validation before start

`Alchemy.Entity` in `apps/alchemy_core/lib/alchemy/entity.ex` sits next to `Alchemy.Event` and `Alchemy.Plugin` because it is public contract. Core calls these callbacks. It holds no game logic.

| Callback | Required | Contract |
|---|---|---|
| `init(attach_data)` | yes | `{:ok, state}` or `{:stop, reason}`. Runs in the entity server on every (re)start with the original `attach_data`. Supervision does not restore state. |
| `handle_event(event, state)` | yes | `{:ok, reply, state}`. Runs in the entity server, one event at a time, with handler context set, so `EventBus.emit/1` inside it propagates correlation and causation. It is not wrapped in `try`: a raise or exit crashes the subtree, which is the failure path. |
| `terminate(reason, state)` | yes | Called on detach, on restart shutdown and after a callback error. The server traps exits so it runs on `:shutdown`. It does not run on `:kill`. |
| `child_specs(attach_data)` | no (`@optional_callbacks`) | Extra processes in the entity's subtree, started before the server. Defaults to `[]`. This is where #21 puts container children. |

`AlchemyCore.EntitySupervisor.attach(entity_id, module, attach_data \\ nil, opts \\ [])` validates before starting anything. It returns `{:ok, branch_pid}` once the entity is **ready** (section 3), or one of these errors:

- `{:error, %AlchemyCore.Entity.ContractError{module: m, missing: [{:init, 1}, ...]}}` when callbacks are missing. Validation uses `Code.ensure_loaded/1` followed by `function_exported?/3` for each required callback. The message names the module and every missing `name/arity`. A module that cannot be loaded gives `reason: :not_loaded`.
- `{:error, {:already_attached, entity_id}}`.
- `{:error, {:init_failed, reason}}`, from `{:stop, reason}` or a crash in the first `init` or a first child start. `attach` returns this only after the branch process is gone.

Validation runs in the caller, before `DynamicSupervisor.start_child/2`. A failed check therefore leaves no child and no registry entry (S5). `opts` accepts `max_restarts` (default 3) and `max_seconds` (default 5).

Other API calls: `detach(entity_id) :: :ok | {:error, :not_found}`, `whereis(entity_id) :: pid | nil` (the ready, live entity server), and `status(entity_id) :: :running | :restarting | :not_found`. `detach/1` waits for an `init/1` that is in progress to return, because supervisors process shutdown only between starts. Tests release any blocked fixture `init` before detaching.

Rejected: relying on `@behaviour` compile warnings. They are not enforced at runtime, and AC4 asks for an attach-time error. Rejected: validating in the server's `init`. A partially started branch would already be registered.

### 2. Supervision shape and restart strategy

```
AlchemyCore.EntitySupervisor      DynamicSupervisor, :one_for_one; branches are restart: :temporary
└─ AlchemyCore.Entity.Branch      Supervisor per entity, :one_for_all, auto_shutdown: :any_significant
   ├─ AlchemyCore.Entity.Watcher  GenServer, restart: :transient, significant: true
   │                              owns readiness, restart count, intensity, failure telemetry
   └─ AlchemyCore.Entity.Subtree  Supervisor, restart: :temporary, :one_for_one, started by the Watcher
      ├─ child_specs(attach_data)...   all forced to restart: :temporary (in order)
      └─ AlchemyCore.Entity.Server     restart: :temporary; GenServer that calls the Alchemy.Entity callbacks
```

**The Watcher is the only process that restarts an entity.** Nothing below it restarts on its own:

- Every process in `Subtree` is `:temporary`. `Subtree` itself is `:temporary` in `Branch`.
- The Watcher monitors every subtree process from a point that precedes readiness (section 5). On the first abnormal exit, it:
  1. records the failure and emits telemetry;
  2. tears the subtree down with `Supervisor.terminate_child(branch, Subtree)`. `Subtree` shuts the remaining children down in reverse start order, and the server's `terminate/2` runs;
  3. starts a fresh `Subtree` with `Supervisor.start_child(branch, subtree_spec)`.
- The Watcher applies the intensity itself: `max_restarts` failures in a sliding `max_seconds` window. A failure beyond that stops the Watcher with `{:shutdown, :max_restarts}`. It is a significant transient child, so `Branch` shuts down cleanly through `auto_shutdown`.
- The branch is `:temporary` under the root, so the root does not restart it, and an entity failure never counts against the root's or `AlchemyCore.Supervisor`'s intensity. The entity is then `:not_found`. The listener, bus, scheduler and other branches are never restarted by an entity failure (S2).
- A crash of the Watcher itself is a core bug. `Branch` (`:one_for_all`, default intensity) restarts the whole branch with a new Watcher and a reset count.

"The entity subtree" has one meaning: the server plus its `child_specs` processes, torn down and restarted together. Per-child restart policy inside a container belongs to #21. Its `child_specs` can contain its own supervisors, whose internal restarts the Watcher does not see. Only the top-level `child_specs` processes and the server are reported.

Rejected: a `:one_for_all`, intensity-0 `Subtree` restarted by a `:rest_for_one` `Branch`. That is the first draft's shape. The OTP supervisor converts a child crash into its own `:shutdown` exit and the reason is lost, so monitors attached after startup race with the crash. Rejected: a hand-written supervisor process that links every child. It would get exact reasons from links, but it reimplements shutdown ordering and hides children from `which_children` and observer. Rejected: entity servers directly under the root `DynamicSupervisor`. The root would carry restart intensity, and no process would survive a restart to hold the count.

### 3. Registration, readiness and addressing

All keys live in the existing `AlchemyCore.Registry`.

| Key | Registered by | Meaning |
|---|---|---|
| `{AlchemyCore.Entity.Branch, id}` | branch (`:via` name) | attached, for the attachment's lifetime |
| `{AlchemyCore.Entity.Watcher, id}` | watcher (`:via` name) | the watcher, for `attach`/`await_ready` calls |
| `{AlchemyCore.Entity, id}` | server, by explicit `Registry.register/3` | **ready**. The value is the incarnation number. |

The server is **not** `:via`-named. It registers its address key itself, and only when the Watcher sends it a `:publish_ready` call, after all of these have happened:

1. `Subtree` started, including `Server.init/1`, which runs `module.init/1`.
2. The Watcher monitored `Subtree` and every child in it.

So a registered address means the entity's `init` is finished and its failures are observed. Between a failure and the next ready, the address key is absent or belongs to a dead pid. Registry replaces a dead pid's entry when the new server registers.

**Status rule**, read from the registry with no process call, and treating dead pids as absent (`Process.alive?/1`, since entities are local):

- live address key → `:running`;
- else live branch key → `:restarting`;
- else `:not_found`.

The address of an entity on the bus is **`target: {:entity, id}`**. Entity IDs are any term. Stable binaries or `{type, key}` tuples are recommended. Other targets keep T30's route-worker behaviour unchanged.

Rejected: a `:via` name for the server as the readiness signal, which the reviewer disproved. Rejected: `{:ok, state, {:continue, ...}}` to run `module.init/1` after registration. Callers would queue behind a slow `init` and time out instead of getting `:entity_restarting` promptly.

### 4. Bus routing and entity event handling

`AlchemyCore.EventBus` maps `target: {:entity, id}` to the route `{:entity, id}`. It looks up the server through `AlchemyCore.EntitySupervisor.whereis/1` and `status/1`, and never starts a `Route` worker for an entity.

- **dispatch/2 (sync).** If the entity is not ready, it returns `{:error, :entity_not_found}` or `{:error, :entity_restarting}` at once, from the status rule. Otherwise it makes `GenServer.call(server, {:dispatch, event}, timeout)`. If that call exits because the server died (`:noproc`, `:killed`, `:shutdown`, `{:shutdown, _}` or any crash reason), the status is re-read and the result is `:entity_restarting` while the branch lives, else `:entity_not_found`. The event may have been partly handled. A timeout stays `{:error, :timeout}`. Validation, `:nested_dispatch` and `HandlerError` results are unchanged. These are exact atoms, so callers can match `{:error, :entity_not_found}` and `{:error, :entity_restarting}` (S3).
- **emit/1 (async).**
  - When the entity is ready, `emit/1` casts the event to the server and returns `{:ok, event}`.
  - When the entity is absent or restarting, the event is not delivered and `emit/1` still returns `{:ok, event}`. The bus fires `[:alchemy, :entity, :event, :dropped]` with measurements `%{count: 1}` and metadata `%{entity_id, reason: :entity_not_found | :entity_restarting, event_id, type}` (S4).
  - As in T30, a cast to a ready server that dies before handling it is lost without a drop event.
- **Entity server.** The server handles `{:dispatch, event}` calls and `{:emit, event}` casts in mailbox order, one at a time (S1). For each event it:
  1. stamps `seq`, per incarnation and starting at 1;
  2. calls `handle_event/2` with the handler context set;
  3. runs the matching sync subscriptions, then enqueues the async subscribers, through the chain extracted from `Route` into `AlchemyCore.EventBus.Route.run_chain(event, results)` (`@doc false`). That keeps T30's subscription semantics for entity targets.

  On success it replies `{:ok, event, [{{:entity, id}, reply} | subscription_results]}`. A failing sync subscription returns T30's `HandlerError` and does not crash the entity. The entity's own callback has already run by then.
- **Ordering guarantee.** Events from one submitter are handled in submission order. Events from different submitters are serialized but not ordered against each other. This is the same rule as T30's routes.
- `stop_route/1` is not used for entities. `detach/1` ends routing because the address key disappears with the server.

**Decision: async drop returns `{:ok, event}`.** The previous draft left this open, and the reviewer accepted it. `emit/1` means "accepted for best-effort delivery". Issue #32 asks for async drops to be "dropped with a metric", and a caller inside a handler has no way to act on an error. The drop is visible through telemetry only.

Rejected: a `Route` worker for `{:target, {:entity, id}}` that calls the entity. That is two serialization points, and the worker would block on the entity. Rejected: routing every target to an entity when one is registered under it. Ad-hoc targets in the T30 tests and plugins would silently change behaviour. Rejected: an error return from `emit/1` for an absent entity, for the reasons in the decision above.

### 5. Failure observation and telemetry

The Watcher (one per branch, `trap_exit`) runs a bring-up for each incarnation N. Attach and restarts use the same path:

1. `Supervisor.start_child(branch, subtree_spec_N)` from the Watcher. This call never runs inside the Watcher's own `init`, so there is no cycle. The Watcher builds `subtree_spec_N` itself, from `child_specs(attach_data)` with `restart: :temporary` forced, then the server spec. It therefore knows the child IDs in start order without asking `which_children`.
2. If that fails (an `init` returns `{:stop, _}`, or a child start fails), the outcome depends on whether the entity was ever ready:
   - **First start:** reply `{:error, {:init_failed, reason}}` to `attach` and stop with `{:shutdown, {:init_failed, reason}}`.
   - **Restart:** count it as a failure with `failed_child` set to the child that failed to start and `reason: {:start_failed, reason}`, then apply the intensity rule.
3. `Process.monitor/1` the `Subtree` pid and each pid from `Supervisor.which_children(subtree)`. A process that already died gets a `DOWN` with reason `:noproc`.
4. `GenServer.call(server, :publish_ready)`. The server registers `{AlchemyCore.Entity, id}` with value N and replies. Then the Watcher replies `:ok` to any pending `attach` (`await_ready`).

**Observation rule.** For incarnation N, the **first** `DOWN` from any of its monitors is the failure, whatever its reason. That includes `:normal` or `:shutdown` exits of a `:temporary` child, because the entity contract has no partial subtree. Only the Watcher stops subtree processes, and it flushes their monitors first, so any `DOWN` it receives is unplanned. Before the Watcher does anything else, it:

1. demonitors every other monitor of incarnation N with `[:flush]`;
2. increments `restart_count` and checks the window;
3. emits telemetry;
4. tears down and, within intensity, brings up N+1.

All of this happens in one Watcher callback. Because no process in the subtree is restarted or shut down by anyone except the Watcher, and the Watcher handles one message at a time:

- the failing process is the only one that exited before the Watcher acted, so `failed_child` and `reason` are exact;
- telemetry for N is emitted before N+1 exists, and before a give-up stops the Watcher;
- teardown exits of N's other processes never produce `DOWN`s, because their monitors are flushed. They can never be misattributed.

The single remaining imprecision is a process that dies between being started and step 3's monitor. Its `DOWN` reason is `:noproc`, reported as `reason: :noproc` with the correct `failed_child`, because the Watcher maps monitor refs to child IDs. That can only happen **before** the entity is ready. After `attach` returns, or after `status/1` is `:running` again, every failure is reported with its real reason.

The event is `[:alchemy, :entity, :failed]`, measurements `%{count: 1}`, metadata:

| Key | Value |
|---|---|
| `entity_id` | the attached ID |
| `module` | the `Alchemy.Entity` module |
| `incarnation` | N, the incarnation that failed (1 for the first start) |
| `subtree` | child IDs of incarnation N in start order, ending with `AlchemyCore.Entity.Server` |
| `failed_child` | the child ID that exited first, or `AlchemyCore.Entity.Subtree` if the `Subtree` supervisor itself died first |
| `reason` | that exit reason, or `{:start_failed, reason}` for a failed restart, or `:noproc` before readiness |
| `restart_count` | failures counted for this attachment, including this one (1 on the first) |
| `max_restarts` | the intensity in effect |
| `action` | `:restart` or `:give_up` when this failure exceeds the intensity |

**Detach and shutdown.** `detach/1` calls `Watcher.detach/1`. The Watcher flushes every monitor of the current incarnation, tears the subtree down, and stops with `{:shutdown, :detached}`. `auto_shutdown` then ends the branch, and `detach/1` waits for the branch's `DOWN`. A clean detach therefore emits no failure event.

When the whole root or application shuts down, `Branch` terminates `Subtree` before the Watcher. The Watcher may then see `Subtree` `DOWN`s first, emit one spurious failure event, and block calling its terminating parent. Its child spec uses `shutdown: :brutal_kill`, so the branch is not delayed. No scenario depends on events during application shutdown, and the docs mention this. The restart count lives in the Watcher and is reset only by a new `attach` or by a Watcher crash.

**Resolved concern from the previous draft.** That draft relied on message ordering between different senders: child `DOWN`s against `Subtree` `DOWN` and against the branch's shutdown. Erlang does not guarantee that order. This design removes the dependency: the first `DOWN` the Watcher receives is a real failure by construction, and everything after it is flushed.

Rejected: parsing SASL supervisor reports through a `:logger` handler. That is a global side channel and fragile under logger config. Rejected: reporting from each child's `terminate/2`. It does not run on `:kill`, and #21's children are arbitrary modules.

## Waves

Four sequential waves. Wave 1 writes the red tests and fixtures. Wave 2 builds the entity runtime and extracts the route chain. Wave 3 wires bus routing onto it. Wave 4 documents the contract for the S6 review. Each wave depends on the files of the one before, so no wave runs tasks in parallel.

### Task 1. Write failing entity scenarios and fixtures
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/entity_event_routing_test.exs, apps/alchemy_core/test/entity_failure_isolation_test.exs, apps/alchemy_core/test/entity_event_availability_test.exs, apps/alchemy_core/test/entity_contract_test.exs, apps/alchemy_core/test/support/fixture_entities.ex, apps/alchemy_core/test/support/entity_helpers.ex
**Covers:** S1, S2, S3, S4, S5

Write the tests against the API in Global constraints. Call core functions that do not exist yet through `apply/3`, as the T30 helpers do, so a missing module shows up as a failing test, not a compile error. Fixture modules in `test/support` must compile now. They use `@behaviour Alchemy.Entity` only where that compiles, and otherwise just define the functions. Assert only the guarantees stated in sections 3–5. In particular, never assert an order between events from different submitter processes.

`entity_helpers.ex`:

- `unique_id/1`;
- `attach!/4` with an `on_exit` detach;
- `attach_telemetry/2` with a unique handler ID, forwarding to the test pid and filtering on `entity_id`, and detached in `on_exit`;
- `await_failure/2`, which receives the next `[:alchemy, :entity, :failed]` for an ID;
- `service_pids/0`, which returns the pids of:
  - `AlchemyCore.Supervisor`, `EventBus`, `TickScheduler` and `EntitySupervisor`;
  - `TcpListener` **and** its single listener child from `Supervisor.which_children(AlchemyCore.TcpListener)`, the ThousandIsland adapter pid.

`fixture_entities.ex`:

- `RecordingEntity`. `init` stores the test pid from `attach_data`. `handle_event` increments a shared `:atomics` overlap counter, reports `{:handling, label, self()}` and waits for `{:release, label}` when the payload asks it to block. It records the max overlap, decrements, and returns `{:ok, label, state}`.
- `CrashingEntity`. It has `child_specs` returning one `FixtureChild` worker that reports `{:child_started, pid}` on start and crashes with the given reason on a `{:crash, reason}` message. The entity itself raises or exits on a `%{crash: reason}` payload.
- `SlowRestartEntity`. `attach_data` carries the test pid and a `:counters` ref. Its `init` increments the counter. On the first `init` it returns at once. On later inits it reports `{:init, self()}` and waits for `:go`. This holds the entity in `:restarting` deterministically, without blocking `attach`.
- `MissingInit`, `MissingHandleEvent`, `MissingTerminate` and `MissingAll`. Each omits callbacks.

Scenarios:

- **S1.** Attach `RecordingEntity`.
  1. From a spawned caller, `dispatch/1` event `a` with `block: true`. Receive `{:handling, :a, _}`. Event `a` is now in progress, so it precedes everything submitted after this point.
  2. From the test process, `emit/1` event `b`, then `emit/1` event `c`. They come from one sender, so their order is defined.
  3. From a second spawned caller, `dispatch/1` event `d`. Its order relative to `b` and `c` is not asserted.
  4. `refute_receive {:handling, _, _}` until the test sends `{:release, :a}`.

  Then assert:
  - `a` is handled first and `b` before `c`;
  - all four events are handled exactly once and the overlap max is 1;
  - both `dispatch` callers get `{:ok, event, [{{:entity, id}, label} | _]}`;
  - the `seq` values the entity saw are `1..4` in handling order.
- **S2.** Attach `CrashingEntity` and an unrelated `RecordingEntity`. Record `service_pids/0`, the unrelated branch and server, and the crashing entity's server, child and branch.
  - **Server crash.** `dispatch` `%{crash: :fixture_crash}`. Assert the caller gets `{:error, :entity_restarting}`. Receive one failure event with:
    - `entity_id`, `incarnation: 1` and `restart_count: 1`;
    - `subtree: [FixtureChild, AlchemyCore.Entity.Server]`;
    - `failed_child: AlchemyCore.Entity.Server`;
    - a `reason` matching the raise;
    - `action: :restart`.

    Wait for `{:child_started, new_child}` and for `status == :running`. Assert the new server and child pids differ from the old ones and the branch pid is unchanged. Assert every `service_pids/0` pid, including the ThousandIsland listener child, and the unrelated branch and server pids are unchanged and alive.
  - **Child crash.** After ready, send the child `{:crash, :child_boom}`. Assert exactly one failure event with `failed_child: FixtureChild` and `reason: :child_boom`. Use `refute_receive` on a second failure for the same incarnation.
  - **Give up.** Attach with `max_restarts: 2`. Crash 3 times, waiting for `:running` between crashes. Assert:
    - `restart_count` goes 1, 2, 3;
    - `action` goes `:restart`, `:restart`, `:give_up`;
    - after the branch's `DOWN` (monitor the branch pid), `status == :not_found`;
    - the `EntitySupervisor` pid and all service pids are unchanged.
- **S3.**
  - Dispatch to a never-attached ID. Assert `{:error, :entity_not_found}`.
  - Attach `SlowRestartEntity`, crash it with `dispatch` `%{crash: :x}`, then receive `{:init, _}`. The old server is now dead, and the new `init` is blocked before ready. Dispatch with `timeout: 5_000`. Assert `{:error, :entity_restarting}` within 100 ms of monotonic time, which proves it did not wait on the blocked server, and that the caller is alive.
  - Send `:go` before `on_exit` detaches.
- **S4.** With a drop telemetry handler attached, `emit/1` 3 events to an absent ID and 3 to a `SlowRestartEntity` held as in S3. Assert:
  - each returns `{:ok, event}`;
  - exactly six `[:alchemy, :entity, :event, :dropped]` events, with matching `event_id`, `entity_id` and `reason`.

  After `:go` and `:running`, dispatch a probe event and assert the entity never reported any of the six.
- **S5.** For each `Missing*` module, `attach/4` returns `{:error, %AlchemyCore.Entity.ContractError{module: m, missing: list}}`, where `list` is exactly the omitted `name/arity` pairs. Its `Exception.message/1` contains the module name and each `name/arity`. Also check a non-existent module, which returns `reason: :not_loaded`. After each failure, assert:
  - `status(id) == :not_found`;
  - `Registry.select` finds no key containing that ID;
  - `DynamicSupervisor.count_children(AlchemyCore.EntitySupervisor)` is unchanged.

After this task the new tests are red and every existing test is still green.

### Task 2. Build the entity runtime: behaviour, root, branch, watcher, server
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy/entity.ex, apps/alchemy_core/lib/alchemy_core/entity_supervisor.ex, apps/alchemy_core/lib/alchemy_core/entity/contract_error.ex, apps/alchemy_core/lib/alchemy_core/entity/branch.ex, apps/alchemy_core/lib/alchemy_core/entity/subtree.ex, apps/alchemy_core/lib/alchemy_core/entity/watcher.ex, apps/alchemy_core/lib/alchemy_core/entity/server.ex, apps/alchemy_core/lib/alchemy_core/event_bus/route.ex
**Covers:** S2, S5

Implement sections 1, 2, 3 and 5 of Global constraints:

- **`EntitySupervisor`.** Turn it into a `DynamicSupervisor` with the same name. Do not touch `application.ex`. Add:
  - `attach/4`: validate, `start_child`, then `Watcher.await_ready/1`. On `{:init_failed, _}`, monitor the branch and wait for its `DOWN` before returning.
  - `detach/1`, `whereis/1` and `status/1`, using the alive-checked status rule.
- **Branch, Subtree, Watcher, Server.** Build them with the registry keys and child options from sections 2 and 3:
  - `Subtree` forces `restart: :temporary` on every child spec.
  - The server registers its address key only in `handle_call(:publish_ready, ...)`.
  - The Watcher implements the bring-up, observation, intensity and detach rules exactly as written. Its child spec uses `shutdown: :brutal_kill`. It runs bring-up from `handle_continue`, never in `init`, and does the flush-before-act in one callback. It keeps a ref-to-child-ID map per incarnation.
- **`route.ex`.** Extract the existing sync-chain-plus-async-enqueue into `run_chain(event, results)`, `@doc false`, and have `Route` call it with no behavioural change. All T30 tests must stay green.
- **Server event handling.** `Server.handle_call({:dispatch, event}, ...)` and `handle_cast({:emit, event}, ...)` implement section 4's per-event steps. Put the handler context under `Subscription.context_key/0` around `handle_event/2`, and delete it afterwards.

S2 and S5 pass after this task. S2's server-crash case expects the bus's `:entity_restarting` reply, which arrives in Task 3, so assert it there if the test needs splitting. S1 passes too when its events are sent straight to the server, but the bus routing is Task 3's.

### Task 3. Route entity-targeted events through the bus
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 2
**Files:** apps/alchemy_core/lib/alchemy_core/event_bus.ex
**Covers:** S1, S3, S4

Implement section 4 in `EventBus`:

- Add `route(%Event{target: {:entity, id}})` → `{:entity, id}`. Resolve it only through `EntitySupervisor.whereis/1` and `status/1`, never by starting a `Route`.
- `dispatch/2` returns `{:error, :entity_not_found | :entity_restarting}` promptly when the entity is not ready, and per the status rule after any call exit caused by the server's death. Keep `{:error, :timeout}` unchanged.
- `emit/1` either casts, or fires `[:alchemy, :entity, :event, :dropped]` with the specified metadata, and returns `{:ok, event}` in both cases.
- Extend the `@spec`s.

Every automated scenario S1–S5 and every existing test pass after this task. Run the test command above, `mix compile --warnings-as-errors` and `mix format --check-formatted`.

### Task 4. Document the entity contract for #21
**Role:** tech-writer
**Tier:** pool
**Wave:** 4
**Depends on:** 3
**Files:** apps/alchemy_core/lib/alchemy/entity.ex, apps/alchemy_core/lib/alchemy_core/entity_supervisor.ex, apps/alchemy_core/lib/alchemy_core/event_bus.ex
**Covers:** S6

Edit `@moduledoc`/`@doc` text only, with no code changes, so that a #21 implementer can build containers from the docs alone:

- **`Alchemy.Entity`.** Each callback, when it runs, return shapes, the crash semantics of `handle_event`, `terminate` caveats (not on `:kill`), `child_specs` as the container hook, and that restarts re-run `init` with the original `attach_data` and do not restore state (#21/#22). Include a minimal example module.
- **`AlchemyCore.EntitySupervisor`.** Cover:
  - the supervision tree diagram;
  - attach, detach, whereis and status, with every error;
  - what validation happens before start;
  - registry keys and the meaning of ready;
  - the Watcher-owned restart, its intensity options and give-up;
  - what gets restarted and what never does, including that restarts inside nested supervisors in `child_specs` are invisible to core;
  - `[:alchemy, :entity, :failed]` with every metadata key, the observation rule, and the `:noproc` before-ready caveat.
- **`AlchemyCore.EventBus`.** Under API and Guarantees:
  - the `{:entity, id}` target;
  - serial per-entity handling and per-submitter order;
  - the result shape with the `{:entity, id}` entry;
  - `:entity_not_found` and `:entity_restarting`;
  - the async drop decision (`{:ok, event}`), the `[:alchemy, :entity, :event, :dropped]` metadata and the lost-cast caveat.

Then walk the S6 review: map each #28 "Supervision and failure boundaries" duty that #21 owns to a documented API. List any gap in the run report. Run the test command and `mix compile --warnings-as-errors` to confirm doc-only changes.
