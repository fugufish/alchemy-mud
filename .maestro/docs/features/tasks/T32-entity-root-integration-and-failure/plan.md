# Plan: Entity root integration and failure contract
**Status:** Approved
**Task:** T32 Entity root integration and failure contract (#32)
**PRD:** GitHub issue #32@5792ec2

## Global constraints

Sources: the acceptance criteria of issue #32, the "Events, ECS, and game tick" and "Supervision and failure boundaries" sections of the architecture comment on #28, and the approved `qa-plan.md` @ `6770e90`. That plan defines S1–S6. S1–S5 are automated. S6 is a manual review of the documented contract against #21's needs. Nothing is user-facing.

**No setup assets.** Beyond the existing `bin/setup`, this task needs no database seeding, migrations, accounts, flags, config keys or external services. Entities are in-memory processes. Persisting or recovering entity state belongs to #21/#22, container semantics to #21/#23, and plugin-defined entity types to #24.

Verified on this worktree (branch @ `663c9c8`, which includes origin/main with T3's listener):

- `AlchemyCore.EntitySupervisor` is a placeholder `Supervisor` with no children. It is the seventh root child, after `AlchemyCore.EventBus` and `AlchemyCore.TickScheduler`, and before `PluginSupervisor`, `ConnectionSupervisor` and `TcpListener`. The root is `:one_for_one`.
- `AlchemyCore.Registries` runs `AlchemyCore.Registry`, a unique-key `Registry`. The bus's route workers register there under `{AlchemyCore.EventBus.Route, route}`, and T3's ThousandIsland adapter under `{AlchemyCore.Transport.ThousandIsland, ref}`. Entity keys below use their own module prefixes, so they cannot collide.
- `Registry` (Elixir 1.20.5) removes a dead process's entry asynchronously, so `Registry.lookup/2` can briefly return a dead pid. `Registry.register/3` on a unique key replaces an entry whose pid is no longer alive.
- **A `:via` Registry name is registered before `init/1` runs** (confirmed by review probe). Registry presence of a `:via`-named process therefore does not mean it is ready.
- **OTP removes an exited `:temporary` child from a supervisor's child list** (confirmed by review). `which_children/1` cannot be used to find a child that died after start.
- `AlchemyCore.EventBus` routes each event to `{:target, target}` or `{:topic, topic}`. It runs one `Route` worker per route. The worker stamps `seq`, runs the matching sync subscriptions in `{order, id}` order and then enqueues the event to the async subscribers. `Subscription.invoke/2` sets the handler context under `Subscription.context_key/0`, which `EventBus.current_event/0` reads.
- `Alchemy.Event.target` accepts any non-nil term. The existing bus tests use `make_ref()` targets, so a reserved `{:entity, id}` target shape does not collide with them.
- `AlchemyCore.TcpListener` (T3) is a `Supervisor`, registered under its module name. It has exactly one child, the transport adapter's listener (ThousandIsland by default), and `TcpListener.port/1` reads it with `Supervisor.which_children/1`.
- `TickScheduler` is registered under its module name. `:telemetry` is a direct dependency of core. Elixir is 1.20.5 on OTP 29.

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
| `terminate(reason, state)` | yes | Called on detach, on restart teardown and after a callback error. The server traps exits so it runs on `:shutdown`. It does not run on `:kill`. |
| `child_specs(attach_data)` | no (`@optional_callbacks`) | Extra processes in the entity's subtree, started before the server, in list order. Defaults to `[]`. This is where #21 puts container children. |

`AlchemyCore.EntitySupervisor.attach(entity_id, module, attach_data \\ nil, opts \\ [])` validates before starting anything. It returns `{:ok, branch_pid}` once the entity is **ready** (section 3), or one of these errors:

- `{:error, %AlchemyCore.Entity.ContractError{module: m, missing: [{:init, 1}, ...]}}` when callbacks are missing. Validation uses `Code.ensure_loaded/1` followed by `function_exported?/3` for each required callback. The message names the module and every missing `name/arity`. A module that cannot be loaded gives `reason: :not_loaded`.
- `{:error, {:already_attached, entity_id}}`.
- `{:error, {:init_failed, {child_id, reason}}}` when the first start of the subtree fails. That covers `{:stop, reason}` from `init/1`, a crash in a child's start, a child exiting before the tree is ready, or the server dying before it can be published. `child_id` names the process. When `attach` returns this, every process and registry entry for the entity is gone.

Validation runs in the caller, before `DynamicSupervisor.start_child/2`. A failed check therefore leaves no child and no registry entry (S5). `opts` accepts `max_restarts` (default 3) and `max_seconds` (default 5).

Other API calls:

- `detach(entity_id) :: :ok | {:error, :not_found}`;
- `whereis(entity_id) :: pid | nil`, the ready, live entity server;
- `status(entity_id) :: :running | :restarting | :not_found`.

An entity whose first start is still in progress reports `:restarting`. The status means "attached but not ready".

**Known limitation for #21: the first start blocks the root.** The first bring-up runs inside `Branch.init/1`. `DynamicSupervisor.start_child/2` on the shared `EntitySupervisor` therefore blocks for the whole duration of the entity's `init/1` and its child starts. During that time, other attaches, detaches and root calls queue behind it. Entity `init/1` and child starts must stay fast, and slow loading belongs after `init`.

`detach/1` waits for an `init/1` that is in progress to return, because the branch handles shutdown only between starts. Tests release any blocked fixture `init` before detaching.

Rejected: relying on `@behaviour` compile warnings. They are not enforced at runtime, and AC4 asks for an attach-time error. Rejected: validating in the server's `init`. A partially started branch would already be registered.

### 2. Supervision shape and restart strategy

```
AlchemyCore.EntitySupervisor     DynamicSupervisor, :one_for_one; branches are restart: :temporary
└─ AlchemyCore.Entity.Branch     GenServer per entity, trap_exit; parent of the subtree; shutdown: :infinity
   ├─ child_specs(attach_data)...     started by the Branch with their start MFA (linked), in order
   └─ AlchemyCore.Entity.Server       started last, linked; calls the Alchemy.Entity callbacks
```

**The Branch is the subtree's parent.** It is a `GenServer` that traps exits. It starts each subtree process itself by calling the child spec's `start` MFA (`start_link`), so each child is **linked to the Branch from the moment it is spawned**. Every exit of a subtree process reaches the Branch as an `{:EXIT, pid, reason}` message carrying the exact reason, even if the child dies immediately after starting. There is no intermediate `Supervisor`, no `which_children/1`, and no monitor attached after the fact.

- **Child specs.** They are normalized with `Supervisor.child_spec/2`. Ids must be unique, and the server's id is `AlchemyCore.Entity.Server`. The start function must return `{:ok, pid}` or `{:ok, pid, info}`. `:ignore` and `{:error, _}` are start failures. The spec's `restart` field is ignored: any exit of any subtree process, including `:normal`, is a subtree failure. `shutdown` is honoured: an integer timeout, `:brutal_kill`, or `:infinity` (the default for `type: :supervisor` children).
- **One unit.** On a failure the Branch tears down the remaining processes in reverse start order, then starts a fresh subtree within the intensity: `max_restarts` failures in a sliding `max_seconds` window. A failure beyond that makes the Branch stop with `{:shutdown, :max_restarts}`.
- **No escalation.** The Branch is `:temporary` under the root, so the root never restarts it and an entity failure never counts against the root's or `AlchemyCore.Supervisor`'s intensity. The entity is then `:not_found`. The listener, bus, scheduler and other branches are never restarted by an entity failure (S2).
- **Branch crashes.** A crash of the Branch itself is a core bug. Its links take the subtree down, the root does not restart it, the entity becomes `:not_found`, and no `:failed` event is emitted. Core and OTP log the crash.
- **Child spec type.** The Branch is a `:worker` with `shutdown: :infinity`, so its own teardown, which honours each child's `shutdown` value, is never cut short. It is not typed `:supervisor` because it does not implement the supervisor call protocol. `AlchemyCore.Entity.Branch.children/1` returns `[{id, pid}]` for introspection.

**The #21 subtree contract.** "The entity subtree" is the server plus the top-level `child_specs` processes. They are started in order, linked to the Branch, torn down in reverse order, and restarted together. A `child_specs` entry may itself be a `Supervisor` with its own policy. Its internal restarts are #21's business and invisible to core. Core sees only its exit.

Rejected, the previous draft's design: a `Watcher` beside a `Subtree` supervisor of `:temporary` children, monitored via `which_children/1`. An exited temporary child disappears from that list. Bring-up in `handle_continue` raced `attach`'s readiness wait, and the Watcher had to stop observing before its own supervisor tore the subtree down. Each fix needed another rule. A parent that starts and links its children removes all three problems structurally.

Rejected: an OTP `Supervisor` per entity (`:one_for_all`, intensity 0) with an observer process. The supervisor turns a child crash into its own `:shutdown` exit, which loses the reason. Rejected: entity servers directly under the root `DynamicSupervisor`. The root would carry restart intensity, and no process would survive a restart to hold the count.

### 3. Registration, readiness and addressing

All keys live in the existing `AlchemyCore.Registry`. Both are registered by **explicit `Registry.register/3`**, never `:via`, so presence means what the table says.

| Key | Registered by | Meaning |
|---|---|---|
| `{AlchemyCore.Entity.Branch, id}` | Branch, first thing in its `init/1` | attached, for the attachment's lifetime. A registration conflict makes `init` stop with `{:already_attached, id}`. |
| `{AlchemyCore.Entity, id}` | Server, in `handle_call(:publish_ready, ...)` | **ready**. The value is the incarnation number. |

**Bring-up and readiness.** The Branch runs this procedure for incarnation N. It runs synchronously, inside `Branch.init/1` for N = 1 and inside the failure handler for later incarnations:

1. Start each spec in order. Record `pid → child_id` immediately after each start returns, before the Branch reads any message. A start failure moves to step 4.
2. **Completeness check.** Selectively receive, with `after 0`, any `{:EXIT, pid, reason}` already queued from a pid of incarnation N. Such a child exited after its start returned. If there is one, go to step 4 with that child and reason.
3. **Publish.** Call `GenServer.call(server, :publish_ready, 5_000)` inside `try`/`catch :exit`. The server registers `{AlchemyCore.Entity, id}` with value N and replies.
   - **The call exits because the server died.** Selectively receive its `{:EXIT, server_pid, reason}`, which is guaranteed because they are linked. Go to step 4 with `AlchemyCore.Entity.Server` and that reason.
   - **The call times out.** The server may be alive but stuck, so the Branch sends `Process.exit(server_pid, :kill)`, then waits for and consumes its `{:EXIT, server_pid, _}`. Go to step 4 with `AlchemyCore.Entity.Server` and `reason: :publish_timeout`.

   A late reply from a timed-out call is discarded by `GenServer.call`'s alias. On success, N is ready.
4. **Bring-up failure.** Tear down the started processes in reverse order (see teardown below).
   - **N = 1:** unregister the branch key and return `{:stop, {:shutdown, {:init_failed, {child_id, reason}}}}` from `init/1`. The `{:shutdown, _}` wrapper keeps OTP from logging a crash report. `DynamicSupervisor.start_child/2` returns that error, and `attach` unwraps it.
   - **N > 1:** count it as a failure, as in section 5, with `reason: {:start_failed, reason}` for a step 1 failure or the exit reason for steps 2–3, then retry or give up.

**Why this answers the readiness questions:**

- `attach` gets the bring-up result as the return value of `start_child`, because the first bring-up runs inside `Branch.init/1`. No separate readiness wait can race a fast failure.
- Ready is published only after every process of N was started, recorded, checked for queued exits, and the server answered. A child that exits after publish is an ordinary failure of a ready entity (section 5).

**Status rule**, read from the registry with no process call, and treating dead pids as absent (`Process.alive?/1`, since entities are local):

- live address key → `:running`;
- else live branch key → `:restarting`;
- else `:not_found`.

The address of an entity on the bus is **`target: {:entity, id}`**. Entity IDs are any term. Stable binaries or `{type, key}` tuples are recommended. Other targets keep T30's route-worker behaviour unchanged.

Rejected: `:via` names as readiness or attachment signals. They are registered before `init` runs. Rejected: `{:ok, state, {:continue, ...}}` for `module.init/1`. Callers would queue behind a slow `init` and time out instead of getting `:entity_restarting` promptly.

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

**Decision: async drop returns `{:ok, event}`.** The reviewer accepted this. `emit/1` means "accepted for best-effort delivery". Issue #32 asks for async drops to be "dropped with a metric", and a caller inside a handler has no way to act on an error. The drop is visible through telemetry only.

Rejected: a `Route` worker for `{:target, {:entity, id}}` that calls the entity. That is two serialization points, and the worker would block on the entity. Rejected: routing every target to an entity when one is registered under it. Ad-hoc targets in the T30 tests and plugins would silently change behaviour. Rejected: an error return from `emit/1` for an absent entity, for the reasons in the decision above.

### 5. Failure observation, teardown and telemetry

**Observation rule.** While incarnation N is ready, the Branch's `handle_info({:EXIT, pid, reason}, state)` treats an `EXIT` from any pid of N as the failure of N, whatever the reason. Only the Branch stops subtree processes, and it consumes those exits inside teardown, so any `EXIT` reaching `handle_info` is unplanned. `EXIT`s from unknown pids are ignored, for example a process whose `start_link` returned an error, or one from an earlier incarnation. In that one callback, the Branch:

1. records `failed_child` (from the `pid → child_id` map) and `reason`;
2. increments `restart_count`, prunes the window and decides `action`;
3. emits telemetry;
4. tears down the rest of N;
5. runs bring-up for N+1, or on `:give_up` stops with `{:shutdown, :max_restarts}`.

The reason is exact because it comes from the link, and the event for N is emitted before N+1 exists and before the Branch stops.

**Teardown** (shared by failure, bring-up failure and shutdown). In reverse start order, for each live process of N:

- `:brutal_kill` → `Process.exit(pid, :kill)`, then wait for the matching `{:EXIT, pid, _}` with no timeout. A kill always produces it.
- otherwise `Process.exit(pid, :shutdown)`, then wait for the matching `{:EXIT, pid, _}` with the spec's timeout. `:infinity` means wait indefinitely. On timeout, send `:kill` and wait for the `EXIT`.

Every path waits for the process's `EXIT` before teardown moves on. No replacement is ever started while an old process, and any name it holds, is still alive. Without the wait, a replacement can fail with `{:error, {:already_started, old_pid}}`.

Teardown consumes each `EXIT` with a selective receive, so it never reaches `handle_info`. The address key disappears when the server dies.

**Detach and shutdown.** `detach/1` calls `DynamicSupervisor.terminate_child(EntitySupervisor, branch_pid)`. The Branch traps exits, so the parent's `:shutdown` makes `GenServer` call `terminate/2`, which runs teardown and emits nothing. Application shutdown takes the same path. Nothing else stops subtree processes, so no subtree `EXIT` can precede the parent's shutdown signal except a genuine failure that happened first. A genuine failure is correctly reported. No false `:failed` event is possible. `detach/1` returns after `terminate_child` returns, by which time the Branch and its subtree are gone.

**The event** is `[:alchemy, :entity, :failed]`, measurements `%{count: 1}`, metadata:

| Key | Value |
|---|---|
| `entity_id` | the attached ID |
| `module` | the `Alchemy.Entity` module |
| `incarnation` | N, the incarnation that failed |
| `subtree` | child IDs of incarnation N in start order, ending with `AlchemyCore.Entity.Server` |
| `failed_child` | the child ID whose exit was observed |
| `reason` | that exit reason, or `{:start_failed, reason}` when a restart's start failed |
| `restart_count` | failures counted for this attachment, including this one (1 on the first) |
| `max_restarts` | the intensity in effect |
| `action` | `:restart`, or `:give_up` when this failure exceeds the intensity |

The first start never emits `:failed`. Its failures are returned by `attach`. The restart count lives in the Branch and is reset only by a new `attach`.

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
- `await_running/2`, a bounded loop: receive with a short `after`, re-check `status/1`, never `Process.sleep`;
- `service_pids/0`, which returns the pids of:
  - `AlchemyCore.Supervisor`, `EventBus`, `TickScheduler` and `EntitySupervisor`;
  - `TcpListener` **and** its single listener child from `Supervisor.which_children(AlchemyCore.TcpListener)`, the ThousandIsland adapter pid.

`fixture_entities.ex`:

- `RecordingEntity`. `init` stores the test pid from `attach_data`. `handle_event` increments a shared `:atomics` overlap counter, reports `{:handling, label, self()}` and waits for `{:release, label}` when the payload asks it to block. It records the max overlap, decrements, and returns `{:ok, label, state}`.
- `CrashingEntity`. It has `child_specs` returning one `FixtureChild` worker that reports `{:child_started, pid}` on start and exits with the given reason on a `{:exit, reason}` message. The entity itself raises on a `%{crash: reason}` payload.
- `SlowRestartEntity`. `attach_data` carries the test pid and a `:counters` ref. Its `init` increments the counter. On the first `init` it returns at once. On later inits it reports `{:init, self()}` and waits for `:go`. This holds the entity in `:restarting` deterministically, without blocking `attach`.
- `StopInitEntity`, whose `init` returns `{:stop, :nope}`.
- `ChildFailsStartEntity`, whose single child's `start_link` returns `{:error, :child_nope}`.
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

    Wait for `{:child_started, new_child}` and `await_running/2`. Assert the new server and child pids differ from the old ones and the branch pid is unchanged. Assert every `service_pids/0` pid, including the ThousandIsland listener child, and the unrelated branch and server pids are unchanged and alive.
  - **Child exit.** After ready, send the child `{:exit, :child_boom}`. Assert exactly one failure event with `failed_child: FixtureChild` and `reason: :child_boom`. Use `refute_receive` on a second event for the same incarnation. Repeat with `{:exit, :normal}`, which must also be reported, with `reason: :normal`.
  - **Give up.** Attach with `max_restarts: 2`. Crash 3 times, using `await_running/2` between crashes. Assert:
    - `restart_count` goes 1, 2, 3;
    - `action` goes `:restart`, `:restart`, `:give_up`;
    - after the branch's `DOWN` (monitor the branch pid), `status == :not_found`;
    - the `EntitySupervisor` pid and all service pids are unchanged.
  - **Detach is silent.** Detach a ready `CrashingEntity`. Assert `:ok`, then that the branch, server and child are all dead and `status == :not_found`. `refute_receive` any `:failed` event.
- **S3.**
  - Dispatch to a never-attached ID. Assert `{:error, :entity_not_found}`.
  - Attach `SlowRestartEntity`, crash it with `dispatch` `%{crash: :x}`, then receive `{:init, _}`. The old subtree is now torn down, and the new `init` is blocked before ready. Dispatch with `timeout: 5_000`. Assert `{:error, :entity_restarting}` within 100 ms of monotonic time, which proves it did not wait on the blocked server, and that the caller is alive.
  - Send `:go` before `on_exit` detaches.
- **S4.** With a drop telemetry handler attached, `emit/1` 3 events to an absent ID and 3 to a `SlowRestartEntity` held as in S3. Assert:
  - each returns `{:ok, event}`;
  - exactly six `[:alchemy, :entity, :event, :dropped]` events, with matching `event_id`, `entity_id` and `reason`.

  After `:go` and `await_running/2`, dispatch a probe event and assert the entity never reported any of the six.
- **S5.**
  - **Missing callbacks.** For each `Missing*` module, `attach/4` returns `{:error, %AlchemyCore.Entity.ContractError{module: m, missing: list}}`, where `list` is exactly the omitted `name/arity` pairs. Its `Exception.message/1` contains the module name and each `name/arity`. Also check a non-existent module, which returns `reason: :not_loaded`.
  - **Failed first start.** `StopInitEntity` returns `{:error, {:init_failed, {AlchemyCore.Entity.Server, :nope}}}`. `ChildFailsStartEntity` returns `{:error, {:init_failed, {FixtureChild, :child_nope}}}`. Both are returned by `attach`, never as `:noproc` or an exit.
  - **No leftovers.** After every failure above, immediately assert:
    - `status(id) == :not_found`;
    - `Registry.select` finds no live key containing that ID;
    - `DynamicSupervisor.count_children(AlchemyCore.EntitySupervisor)` is unchanged;
    - no `:failed` event was emitted.

After this task the new tests are red and every existing test is still green.

### Task 2. Build the entity runtime: behaviour, root, branch, server
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy/entity.ex, apps/alchemy_core/lib/alchemy_core/entity_supervisor.ex, apps/alchemy_core/lib/alchemy_core/entity/contract_error.ex, apps/alchemy_core/lib/alchemy_core/entity/branch.ex, apps/alchemy_core/lib/alchemy_core/entity/server.ex, apps/alchemy_core/lib/alchemy_core/event_bus/route.ex
**Covers:** S2, S5

Implement sections 1, 2, 3 and 5 of Global constraints:

- **`EntitySupervisor`.** Turn it into a `DynamicSupervisor` with the same name. Do not touch `application.ex`. Add:
  - `attach/4`: validate, then `start_child` a Branch, and unwrap `{:shutdown, {:init_failed, _}}` and `{:shutdown, {:already_attached, _}}`;
  - `detach/1` via `terminate_child`;
  - `whereis/1` and `status/1`, using the alive-checked status rule.
- **`Branch`.** A `GenServer`, `restart: :temporary`, `shutdown: :infinity`, that traps exits. It implements:
  - explicit branch-key registration;
  - bring-up with start-and-record, the completeness check and a guarded publish;
  - the observation rule, intensity, teardown and `terminate/2` exactly as written;
  - `children/1`.

  Keep bring-up and teardown as small, separately tested private functions. Bound the selective receives so they match only pids of the current incarnation.
- **`Server`.** Registers the address key only in `handle_call(:publish_ready, ...)`. It traps exits so `terminate/2` calls the entity's `terminate/2` on `:shutdown`.
- **`route.ex`.** Extract the existing sync-chain-plus-async-enqueue into `run_chain(event, results)`, `@doc false`, and have `Route` call it with no behavioural change. All T30 tests must stay green.
- **Server event handling.** `Server.handle_call({:dispatch, event}, ...)` and `handle_cast({:emit, event}, ...)` implement section 4's per-event steps. Put the handler context under `Subscription.context_key/0` around `handle_event/2`, and delete it afterwards.

S2's failure-telemetry, child-exit, give-up and detach cases, and all of S5, pass after this task. S2's server-crash case needs the bus's `:entity_restarting` reply, which is Task 3's. S1 passes too when its events are sent straight to the server, but the bus routing is Task 3's.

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
**Files:** apps/alchemy_core/lib/alchemy/entity.ex, apps/alchemy_core/lib/alchemy_core/entity_supervisor.ex, apps/alchemy_core/lib/alchemy_core/entity/branch.ex, apps/alchemy_core/lib/alchemy_core/event_bus.ex
**Covers:** S6

Edit `@moduledoc`/`@doc` text only, with no code changes, so that a #21 implementer can build containers from the docs alone:

- **`Alchemy.Entity`.** Each callback, when it runs, return shapes, the crash semantics of `handle_event`, `terminate` caveats (not on `:kill`), `child_specs` as the container hook, and that restarts re-run `init` with the original `attach_data` and do not restore state (#21/#22). Include a minimal example module, with one child.
- **`AlchemyCore.EntitySupervisor`.** Cover:
  - the supervision tree diagram;
  - attach, detach, whereis and status, with every error, including `{:init_failed, {child_id, reason}}`;
  - what validation happens before start;
  - registry keys and the meaning of ready;
  - restart intensity options and give-up;
  - what gets restarted and what never does.
- **`AlchemyCore.Entity.Branch`.** Cover:
  - the subtree contract: linked children, start order, reverse-order teardown honouring `shutdown`, any exit (including `:normal`) as failure, and the ignored `restart` field;
  - that a nested supervisor's internal restarts are invisible to core;
  - `[:alchemy, :entity, :failed]` with every metadata key and the observation rule;
  - that the first start never emits `:failed`;
  - that the first start blocks the shared `EntitySupervisor` for the duration of entity `init`.
- **`AlchemyCore.EventBus`.** Under API and Guarantees:
  - the `{:entity, id}` target;
  - serial per-entity handling and per-submitter order;
  - the result shape with the `{:entity, id}` entry;
  - `:entity_not_found` and `:entity_restarting`, which includes a first start in progress;
  - the async drop decision (`{:ok, event}`), the `[:alchemy, :entity, :event, :dropped]` metadata and the lost-cast caveat.

Then walk the S6 review: map each #28 "Supervision and failure boundaries" duty that #21 owns to a documented API. List any gap in the run report. Run the test command and `mix compile --warnings-as-errors` to confirm doc-only changes.
