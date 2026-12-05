# Plan: Entity root integration and failure contract
**Status:** Draft
**Task:** T32 Entity root integration and failure contract (#32)
**PRD:** GitHub issue #32@5792ec2

## Global constraints

Sources: the acceptance criteria of issue #32, the "Events, ECS, and game tick" and "Supervision and failure boundaries" sections of the architecture comment on #28, and the approved `qa-plan.md` @ `6770e90`. That plan defines S1–S6. S1–S5 are automated. S6 is a manual review of the documented contract against #21's needs. Nothing is user-facing.

**No setup assets.** Beyond the existing `bin/setup`, this task needs no database seeding, migrations, accounts, flags, config keys or external services. Entities are in-memory processes. Persisting or recovering entity state belongs to #21/#22, container semantics to #21/#23, and plugin-defined entity types to #24.

Verified on this worktree (main @ `5792ec2`):

- `AlchemyCore.EntitySupervisor` is a placeholder `Supervisor` with no children. It is the seventh root child, after `AlchemyCore.EventBus` and `AlchemyCore.TickScheduler`, and before `PluginSupervisor`, `ConnectionSupervisor` and `TcpListener`. The root is `:one_for_one`.
- `AlchemyCore.Registries` runs `AlchemyCore.Registry`, a unique-key `Registry`. The bus's route workers register there under `{AlchemyCore.EventBus.Route, route}`.
- `AlchemyCore.EventBus` routes each event to `{:target, target}` or `{:topic, topic}`. It runs one `Route` worker per route. The worker stamps `seq`, runs the matching sync subscriptions in `{order, id}` order and then enqueues the event to the async subscribers. `Subscription.invoke/2` sets the handler context under `Subscription.context_key/0`, which `EventBus.current_event/0` reads.
- `Alchemy.Event.target` accepts any non-nil term. The existing bus tests use `make_ref()` targets, so a reserved `{:entity, id}` target shape does not collide with them.
- `TcpListener` and `TickScheduler` are registered under their module names. `:telemetry` is a direct dependency of core.

Everything else in this section is design for this task, not existing behaviour.

**Coordination.** T31 owns `tick_scheduler.ex` and runs in parallel. No task here edits it. **`application.ex` is not changed.** `AlchemyCore.EntitySupervisor` keeps its module name, registered name, child id and position. Only its own `child_spec`/`init` changes, from a `Supervisor` to a `DynamicSupervisor`, and its child type stays `:supervisor`. `supervision_order_test.exs` must stay green unchanged.

**Test and validation commands.** Task 1 alone writes the failing tests for S1–S5. Later tasks must not weaken them. Run from the umbrella root:

```bash
bin/setup
set -a; . ./.env.worktree; set +a
mix test
```

Also run `mix compile --warnings-as-errors` and `mix format --check-formatted`. Never hard-code a port. Entity tests use the core tree that the test VM already booted. They are `async: false`, use a unique entity ID per test, detach in `on_exit`, attach telemetry handlers with unique IDs filtered on that test's entity ID, and synchronize with `send`/`receive` barriers and monitors, never `Process.sleep`.

### 1. Entity behaviour and validation before start

`Alchemy.Entity` in `apps/alchemy_core/lib/alchemy/entity.ex` sits next to `Alchemy.Event` and `Alchemy.Plugin` because it is public contract. Core calls these callbacks. It holds no game logic.

| Callback | Required | Contract |
|---|---|---|
| `init(attach_data)` | yes | `{:ok, state}` or `{:stop, reason}`. Runs in the entity server on every (re)start with the original `attach_data`. Supervision does not restore state. |
| `handle_event(event, state)` | yes | `{:ok, reply, state}`. Runs in the entity server, one event at a time, with handler context set, so `EventBus.emit/1` inside it propagates correlation and causation. It is not wrapped in `try`: a raise or exit crashes the subtree, which is the failure path. |
| `terminate(reason, state)` | yes | Called on detach, on restart shutdown and after a callback error. The server traps exits so it runs on `:shutdown`. It does not run on `:kill`. |
| `child_specs(attach_data)` | no (`@optional_callbacks`) | Extra processes in the entity's subtree, started before the server. Defaults to `[]`. This is where #21 puts container children. |

`AlchemyCore.EntitySupervisor.attach(entity_id, module, attach_data \\ nil, opts \\ [])` validates before starting anything. It returns:

- `{:error, %AlchemyCore.Entity.ContractError{module: m, missing: [{:init, 1}, ...]}}` when callbacks are missing. Validation uses `Code.ensure_loaded/1` followed by `function_exported?/3` for each required callback. The message names the module and every missing `name/arity`. A module that cannot be loaded gives `reason: :not_loaded`.
- `{:error, {:already_attached, entity_id}}`, `{:error, {:init_failed, reason}}` (from `{:stop, reason}` or a crash in the first `init`), or `{:ok, branch_pid}`.

Validation runs in the caller, before `DynamicSupervisor.start_child/2`. A failed check therefore leaves no child and no registry entry (S5). A failed first start is rolled back by `start_child` itself. `opts` accepts `max_restarts` (default 3) and `max_seconds` (default 5).

Other API calls: `detach(entity_id) :: :ok | {:error, :not_found}`, `whereis(entity_id) :: pid | nil` (the live entity server), and `status(entity_id) :: :running | :restarting | :not_found`.

Rejected: relying on `@behaviour` compile warnings. They are not enforced at runtime, and AC4 asks for an attach-time error. Rejected: validating in the server's `init`. A partially started branch would already be registered.

### 2. Supervision shape and restart strategy

```
AlchemyCore.EntitySupervisor      DynamicSupervisor, :one_for_one; branches are restart: :temporary
└─ AlchemyCore.Entity.Branch      Supervisor per entity, :rest_for_one, max_restarts/max_seconds from attach opts
   ├─ AlchemyCore.Entity.Watcher  GenServer: owns restart count and emits failure telemetry
   └─ AlchemyCore.Entity.Subtree  Supervisor, :one_for_all, max_restarts: 0
      ├─ child_specs(attach_data)...   (in order)
      └─ AlchemyCore.Entity.Server     GenServer that calls the Alchemy.Entity callbacks
```

- Any crash in the subtree, whether the server or one of its children, terminates the whole `Subtree`. Its intensity of 0 makes it exit at once. `Branch` (`:rest_for_one`) restarts only `Subtree`, and `Watcher` survives with its count. That restart counts against the branch's intensity.
- When the branch exceeds its intensity, it exits. It is `:temporary` under the root, so the root does not restart it, and the failure never counts against the root's or `AlchemyCore.Supervisor`'s intensity. The entity is then `:not_found`. The listener, bus, scheduler and other branches are never restarted by an entity failure (S2).
- `Subtree` restarting as one unit gives "the entity subtree" a single meaning: the server plus its `child_specs` processes, all restarted together. Per-child restart policy inside a container belongs to #21, which can nest its own supervisors inside `child_specs`.

Rejected: entity servers directly under the root `DynamicSupervisor`. The root would then carry restart intensity, and no process would survive a restart to hold the count. Rejected: the placeholder root as a static `Supervisor`. Entities attach at runtime. Rejected: one core-wide failure tracker process. It would be a single bottleneck and need a new root child or a change to `application.ex`.

### 3. Registration and addressing

All names live in the existing `AlchemyCore.Registry`, using `:via` tuples. The registry removes an entry when its process dies.

| Key | Process | Meaning |
|---|---|---|
| `{AlchemyCore.Entity.Branch, id}` | branch | attached (for the attachment's lifetime) |
| `{AlchemyCore.Entity.Watcher, id}` | watcher | failure reporter |
| `{AlchemyCore.Entity.Subtree, id}` | subtree | current incarnation |
| `{AlchemyCore.Entity, id}` | server | can take events now |

Entity IDs are any term. Stable binaries or `{type, key}` tuples are recommended. **An event addresses an entity with `target: {:entity, id}`**. Other targets keep T30's route-worker behaviour unchanged.

Availability is read from the registry with no process call:

- server registered → `:running`;
- branch registered but no server → `:restarting`;
- neither → `:not_found`.

### 4. Bus routing and entity event handling

`AlchemyCore.EventBus` maps `target: {:entity, id}` to the route `{:entity, id}`. It looks up the server in the registry and never starts a `Route` worker for an entity.

- **dispatch/2 (sync).** `GenServer.call(server, {:dispatch, event}, timeout)`. If no server is registered, it returns `{:error, :entity_not_found}` or `{:error, :entity_restarting}` from the status rule above, at once. If the call exits with `:noproc` or the server's death, the status is re-read: `:entity_restarting` while the branch lives, else `:entity_not_found`. The event may have been partly handled. A timeout stays `{:error, :timeout}`. Validation, `:nested_dispatch` and `HandlerError` results are unchanged. These are exact atoms, so callers can match `{:error, :entity_not_found}` and `{:error, :entity_restarting}` (S3).
- **emit/1 (async).** `GenServer.cast` to the server, returning `{:ok, event}`. When the entity is absent or restarting, the event is not delivered, `emit/1` still returns `{:ok, event}`, and the bus fires `[:alchemy, :entity, :event, :dropped]` with measurements `%{count: 1}` and metadata `%{entity_id, reason: :entity_not_found | :entity_restarting, event_id, type}` (S4). As with T30, a cast to a server that dies before handling it is lost without a drop event. The moduledoc states this.
- **Entity server.** The server handles `{:dispatch, event}` calls and `{:emit, event}` casts in mailbox order, so per-target ordering and serial handling follow from the mailbox (S1). For each event it:
  1. stamps `seq` (per incarnation, starting at 1);
  2. calls `handle_event/2` with the handler context set;
  3. runs the matching sync subscriptions, then enqueues the async subscribers. It does this through the chain that is extracted from `Route` into `AlchemyCore.EventBus.Route.run_chain(event, results)`, `@doc false`. That keeps T30's subscription semantics for entity targets.

  On success it replies `{:ok, event, [{{:entity, id}, reply} | subscription_results]}`. A failing sync subscription returns T30's `HandlerError` and does not crash the entity. The entity's own callback has already run by then.
- `stop_route/1` is not used for entities. `detach/1` ends routing because the server's registration disappears.

Rejected: keep a `Route` worker for `{:target, {:entity, id}}` that calls the entity. That is two serialization points and two mailboxes, and the route worker would block on the entity. Rejected: route every target to an entity when one is registered under it. Ad-hoc targets in the T30 tests and plugins would silently change behaviour. Rejected: an error return from `emit/1` for an absent entity. The issue specifies drop-and-count for async, and handlers inside a handler cannot act on it.

### 5. Failure telemetry

`AlchemyCore.Entity.Watcher` is produced per branch:

1. When the server starts, it calls `Watcher.attach(id, self())` synchronously before `init/1` returns. The watcher then monitors the server and the current `Subtree` (looked up by its registry key, which exists before `Subtree` runs `init`). There is no race window.
2. After that call returns, the watcher lists the subtree's children with `Supervisor.which_children/1` in a `handle_continue` and monitors each one.
3. Within one incarnation, the first `DOWN` whose reason is not `:normal`, `:shutdown` or `{:shutdown, _}` is the failure reason. When the `Subtree` monitor fires, the watcher emits one event for that incarnation.

The event is `[:alchemy, :entity, :failed]`, measurements `%{count: 1}`, metadata:

| Key | Value |
|---|---|
| `entity_id` | the attached ID |
| `module` | the `Alchemy.Entity` module |
| `subtree` | child IDs of the failed incarnation in start order, ending with `AlchemyCore.Entity.Server` |
| `failed_child` | ID of the process whose reason is reported |
| `reason` | that exit reason (falls back to the `Subtree` exit reason if none was seen) |
| `restart_count` | subtree failures for this attachment, including this one (1 on the first) |
| `max_restarts` | the branch intensity in effect |

A clean detach (`:shutdown`) emits nothing. When the branch gives up, the last failure is still reported, because the `Subtree` `DOWN` arrives before the branch's shutdown `EXIT` (the watcher traps exits). The entity then reports `:not_found`. The restart count lives in the watcher and is reset only by a new `attach`.

Rejected: parsing SASL supervisor reports through a `:logger` handler. That is a global side channel and fragile under logger config. Rejected: reporting from the server's `terminate/2`. It does not run on `:kill` or when a sibling crashes.

## Waves

Four sequential waves. Wave 1 writes the red tests and fixtures. Wave 2 builds the entity runtime and extracts the route chain. Wave 3 wires bus routing onto it. Wave 4 documents the contract for the S6 review. Each wave depends on the files of the one before, so no wave runs tasks in parallel.

### Task 1. Write failing entity scenarios and fixtures
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/entity_event_routing_test.exs, apps/alchemy_core/test/entity_failure_isolation_test.exs, apps/alchemy_core/test/entity_event_availability_test.exs, apps/alchemy_core/test/entity_contract_test.exs, apps/alchemy_core/test/support/fixture_entities.ex, apps/alchemy_core/test/support/entity_helpers.ex
**Covers:** S1, S2, S3, S4, S5

Write the tests against the API in Global constraints. Call core functions that do not exist yet through `apply/3`, as the T30 helpers do, so a missing module shows up as a failing test, not a compile error. Fixture modules in `test/support` must compile now. They use `@behaviour Alchemy.Entity` only where that compiles, and otherwise just define the functions.

`entity_helpers.ex`:

- `unique_id/1`;
- `attach!/3` with an `on_exit` detach;
- `attach_telemetry/2` with a unique handler ID, forwarding to the test pid and filtering on `entity_id`, and detached in `on_exit`;
- `await_server/2`, which polls the registry status via `apply` in a bounded receive loop on monitors, with no sleeps.

`fixture_entities.ex`:

- `RecordingEntity`. `init` stores the test pid from `attach_data`. `handle_event` increments a shared `:atomics` overlap counter, reports `{:handling, n, self()}` and waits for `{:release, n}` when the payload asks it to block. It records the max overlap, decrements, and returns `{:ok, n, state}`.
- `CrashingEntity`. It has `child_specs` returning one `FixtureChild` worker that reports its pid on start. It crashes on a `%{crash: reason}` payload, or on a direct `{:crash, reason}` message.
- `SlowInitEntity`. Its `init` reports `{:init, self()}` and waits for `:go`. Tests use it to hold an entity in `:restarting` deterministically.
- `MissingInit`, `MissingHandleEvent`, `MissingTerminate` and `MissingAll`. Each omits callbacks.

Scenarios:

- **S1.** Attach `RecordingEntity`. Dispatch event 1 asking it to block, from a spawned caller. After `{:handling, 1, _}`, submit event 2 by `emit/1` and by a second `dispatch/1`. Assert no `{:handling, 2, _}` arrives before `{:release, 1}`. Release, then assert handling order 1, 2, 3, overlap max 1, and that every `{:ok, event, [{{:entity, id}, n} | _]}` carries an increasing `seq`.
- **S2.** Attach `CrashingEntity` and an unrelated `RecordingEntity`. Record the pids of:
  - `TcpListener`, `EventBus`, `TickScheduler`, `EntitySupervisor` and `AlchemyCore.Supervisor`;
  - the unrelated branch and server;
  - the crashing entity's server, child, subtree and branch.

  Crash it via `dispatch` with `%{crash: :fixture_crash}`. Await `[:alchemy, :entity, :failed]` with `entity_id`, `reason: :fixture_crash`, `restart_count: 1`, `subtree` containing the child ID and `AlchemyCore.Entity.Server`, and `failed_child: AlchemyCore.Entity.Server`. Await new server and child pids, both different from the old ones. Assert the branch pid is unchanged and that every service pid and the unrelated branch/server pids are unchanged and alive. Add a second case that crashes the child instead and asserts `failed_child` is the child ID with its reason. Add a third case: crash `max_restarts + 1` times. Assert `restart_count` increments each time and the last one is reported, then the entity becomes `:not_found` while the `EntitySupervisor` pid is unchanged.
- **S3.** Dispatch to a never-attached ID and assert `{:error, :entity_not_found}`. Hold a `SlowInitEntity` in restart: crash it, receive `{:init, pid}`, but do not send `:go`. Then dispatch and assert `{:error, :entity_restarting}`. Assert that each call returns within 1 s (`timeout: 1_000` is not reached) and that the caller is alive.
- **S4.** With a drop telemetry handler attached, `emit/1` 3 events to an absent ID and 3 to a restarting `SlowInitEntity`. Assert each returns `{:ok, event}`, and assert six `[:alchemy, :entity, :event, :dropped]` events with matching `event_id`, `entity_id` and reasons. After `:go`, assert the entity handled none of them.
- **S5.** For each `Missing*` module, `attach/3` returns `{:error, %AlchemyCore.Entity.ContractError{module: m, missing: list}}`, where `list` is exactly the omitted `name/arity` pairs. Its `Exception.message/1` contains the module name and each `name/arity`. Also check a non-existent module, which returns `reason: :not_loaded`. After each failure, assert `status(id) == :not_found`, no registry key with that ID exists, and the count of `DynamicSupervisor.count_children(AlchemyCore.EntitySupervisor)` is unchanged.

After this task the new tests are red and every existing test is still green.

### Task 2. Build the entity runtime: behaviour, root, branch, watcher, server
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy/entity.ex, apps/alchemy_core/lib/alchemy_core/entity_supervisor.ex, apps/alchemy_core/lib/alchemy_core/entity/contract_error.ex, apps/alchemy_core/lib/alchemy_core/entity/branch.ex, apps/alchemy_core/lib/alchemy_core/entity/subtree.ex, apps/alchemy_core/lib/alchemy_core/entity/watcher.ex, apps/alchemy_core/lib/alchemy_core/entity/server.ex, apps/alchemy_core/lib/alchemy_core/event_bus/route.ex
**Covers:** S2, S5

Implement sections 1, 2, 3 and 5 of Global constraints:

- Turn `EntitySupervisor` into a `DynamicSupervisor` with the same name. Add `attach/4`, `detach/1`, `whereis/1` and `status/1`. Do not touch `application.ex`.
- Build `Branch`, `Subtree`, `Watcher` and `Server` with the registry keys from section 3.
- In `route.ex`, extract the existing sync-chain-plus-async-enqueue into `run_chain(event, results)`, `@doc false`, and have `Route` call it with no behavioural change. All T30 tests must stay green.
- `Server.handle_call({:dispatch, event}, ...)` and `handle_cast({:emit, event}, ...)` implement section 4's per-event steps. Put the handler context under `Subscription.context_key/0` around `handle_event/2`, and delete it afterwards.

S2 and S5 pass after this task. S1 passes too when its events are sent straight to the server, but the bus routing is Task 3's.

### Task 3. Route entity-targeted events through the bus
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 2
**Files:** apps/alchemy_core/lib/alchemy_core/event_bus.ex
**Covers:** S1, S3, S4

Implement section 4 in `EventBus`:

- Add `route(%Event{target: {:entity, id}})` → `{:entity, id}`. Look up the server with the registry lookup that Task 2 exposes, never `Route` start.
- `dispatch/2` returns `{:error, :entity_not_found | :entity_restarting}` per the status rule, including after a call exit (`:noproc`, `:killed`, `:shutdown` or another death reason) during the call. Keep `{:error, :timeout}` unchanged.
- `emit/1` casts, or fires `[:alchemy, :entity, :event, :dropped]` with the specified metadata and returns `{:ok, event}`.
- Extend the `@spec`s.

Every automated scenario S1–S5 and every existing test pass after this task. Run `mix test`, `mix compile --warnings-as-errors` and `mix format --check-formatted`.

### Task 4. Document the entity contract for #21
**Role:** tech-writer
**Tier:** pool
**Wave:** 4
**Depends on:** 3
**Files:** apps/alchemy_core/lib/alchemy/entity.ex, apps/alchemy_core/lib/alchemy_core/entity_supervisor.ex, apps/alchemy_core/lib/alchemy_core/event_bus.ex
**Covers:** S6

Edit `@moduledoc`/`@doc` text only, with no code changes, so that a #21 implementer can build containers from the docs alone:

- **`Alchemy.Entity`.** Each callback, when it runs, return shapes, the crash semantics of `handle_event`, `terminate` caveats (not on `:kill`), `child_specs` as the container hook, and that restarts re-run `init` with the original `attach_data` and do not restore state (#21/#22). Include a minimal example module.
- **`AlchemyCore.EntitySupervisor`.** The supervision tree diagram. Attach, detach, whereis and status, with every error. What validation happens before start. Registry keys. Restart strategy and intensity options. What gets restarted, and what never does. `[:alchemy, :entity, :failed]` with every metadata key, including `subtree`, `failed_child` and `restart_count` semantics.
- **`AlchemyCore.EventBus`.** Under API and Guarantees: the `{:entity, id}` target, serial per-entity handling, the result shape with the `{:entity, id}` entry, `:entity_not_found`/`:entity_restarting`, `[:alchemy, :entity, :event, :dropped]` metadata and the lost-cast caveat.

Then walk the S6 review: map each #28 "Supervision and failure boundaries" duty that #21 owns to a documented API. List any gap in the run report. Run `mix compile --warnings-as-errors` and `mix test` to confirm doc-only changes.
