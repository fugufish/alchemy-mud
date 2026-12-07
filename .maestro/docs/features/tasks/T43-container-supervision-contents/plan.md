# Plan: Container supervision and Contents
**Status:** Draft
**Task:** T43 Container supervision: Contents supervisor and parented attach (#43)
**PRD:** GitHub issue #43@e83c82d4c95252818b717576dd833609a89fa7b3

## Global constraints

Sources: issue #43 as supplied by the controller is the product source of truth; the approved `qa-plan.md` @ `1a029b7` defines S1–S11. All scenarios are automated and none is user-facing. No `architecture.md` or `ux.md` exists for T43. T32's approved plan is the format and runtime-contract reference. This task adds in-memory containment only: no persistence, rehydration, moving children, entity type registration, or ETS index.

**No setup assets.** Beyond the existing `bin/setup`, no seed data, migrations, accounts, flags, config keys, external services, or ports are needed. Use the normal core application tree in ExUnit. Fixtures and unique IDs live in the existing test support files.

**Verified project facts, not proposals:**

- `EntitySupervisor` is a named `DynamicSupervisor` with `:one_for_one`. Its `attach/4` validates required callbacks before starting a temporary `Branch`; `detach/1` currently terminates that Branch at the root. `whereis/1` returns the ready Server, and `status/1` distinguishes ready, restarting, and absent from live Registry entries.
- `Branch` is a GenServer that traps child exits. On failure it counts against its own `max_restarts`/`max_seconds`, emits `[:alchemy, :entity, :failed]`, tears down and restarts its children, and keeps its own PID. On give-up it exits `{:shutdown, :max_restarts}`. Its default whole-subtree behavior and the four existing entity test files must remain unchanged for root entities.
- `Server` registers `{AlchemyCore.Entity, id}` only after readiness publication and serializes event handling. `EventBus.emit/1` already accepts `target: {:entity, id}`; `Alchemy.Event` requires `type`, `schema_version`, `source`, route, and a map payload.
- OTP 29 probes in this worktree confirmed that a `:rest_for_one` supervisor restarts the failed child and later children, while an end-of-list Server failure leaves earlier helper and Contents PIDs alone. A `:temporary` child that exits is removed from a `:one_for_one` supervisor rather than restarted. A linked child that sends a final-cause notice before exiting `{:shutdown, :max_restarts}` delivers the notice before its `EXIT`, and a monitor observes that exact exit reason. These are OTP checks; the proposed `Branch` and `Contents` implement their own bookkeeping in the existing T32 style.

**Design decisions and boundaries:**

1. Add only an optional `container?/0` callback to `Alchemy.Entity`, returning `true` or `false`; absent means `false`. `attach/4` may override it with `container: true | false`. Resolve the flag once before starting a Branch and pass the resolved value internally. Validate a bad flag before start. F3 may later source the value from entity-type metadata. T42 is independently adding migrations, UUIDv7, `Alchemy.Component`, `Alchemy.Entity.Components`, and a store. T43 must not touch those files. Its edit to `apps/alchemy_core/lib/alchemy/entity.ex` is a small, self-contained callback declaration and optional-callback registration; do not rewrite existing callbacks or the moduledoc.
2. `Branch` accepts opt-in `strategy: :one_for_all | :rest_for_one`, default `:one_for_all`. Containers force `:rest_for_one`, with `module.child_specs(attach_data)` helpers first, the reserved `Contents` child second, and `Server` last. Reject a helper that claims the reserved `Contents` or `Server` child ID via the existing invalid-spec error path. On a container Server exit, restart only Server; on Contents exit, restart Contents and Server; on an earlier helper exit, restart it and all later children. Preserve the prefix processes and their PIDs. Each Branch owns its own sliding failure window. A partial `:rest_for_one` restart uses the stored specs for the replaced suffix; a full restart reruns `child_specs/1`. Root `:one_for_all` behavior, including its callback rerun, stays as T32 specified. Rejected: changing the root strategy or delegating Branch restart intensity to its parent.
3. New `AlchemyCore.Entity.Contents` is a linked, exit-trapping GenServer in the style of `Branch`. It starts and tracks child Branches as temporary, one-for-one children, with `start_child/2`, `terminate_child/2`, and `children/1 :: [{entity_id, branch_pid}]` in attach order. `children/1` filters dead PIDs even if their `EXIT` is still queued. A child Branch's internal Server restart never restarts Contents or a sibling. Contents does not replace a stopped Branch; it removes it after observing its exit. Rejected: a plain `DynamicSupervisor` alone, because it removes temporary children but exposes neither the final failure cause nor a per-container child listing and notification path.
4. `EntitySupervisor.attach/4` without `parent:` uses the root exactly as today. With `parent: parent_id`, validate the module and parent before starting anything, then synchronously call that parent's live Contents to start the Branch. Unknown parent returns `{:error, {:parent_not_found, parent_id}}`; attached non-container returns `{:error, {:parent_not_container, parent_id}}`; a container whose Contents disappears during the call returns `{:error, {:parent_unavailable, parent_id}}`, with no orphan Branch. Parent lookup uses live Branch/Contents Registry entries and a `Branch.container?/1` query, not the ready Server, so a Server-only restart does not make an otherwise valid parent disappear. Record the parent ID with the Branch registration so `detach/1` targets the correct Contents rather than the root. A concurrently dying parent may change a successful attach into an immediately stopped child; no durability is promised. Rejected: accepting a parent ID but starting under the root, or treating an unready/non-container parent as root.
5. `Contents.children(contents_pid)` is the authoritative live `[{id, branch_pid}]` listing. `AlchemyCore.Entity.Server.children(container_server_pid)` calls its own Contents and returns `{:ok, [id]}`; for a non-container Server it returns `{:error, :not_container}`. The Server obtains the Contents PID by the container ID's Registry key, so a Server-only restart preserves the listing. Neither API queries an ETS index or persistent store. The listing excludes a Branch once its exit has been processed; readiness of a restarting child Server is exposed separately by `EntitySupervisor.status/1`.
6. On a child Branch give-up, keep the final cause from its last `[:alchemy, :entity, :failed]` failure, not the generic `{:shutdown, :max_restarts}` exit reason. The Branch sends `{:child_give_up, branch_pid, child_id, reason}` to its Contents before stopping. Contents correlates that notice with the subsequent linked `EXIT`, removes the child, then calls `EventBus.emit/1` with `type: :child_failed`, `schema_version: 1`, `source: {:system, :entity_supervision}`, `target: {:entity, container_id}`, and `payload: %{child_id: child_id, reason: reason}`. This is best-effort in-memory delivery through the container's ordinary entity address. A deliberate `detach/1` sends no failure message. Unexpected Branch exits are removed and reported with their actual exit reason. Rejected: parsing Logger/SASL reports or inferring the final cause from `{:shutdown, :max_restarts}`.
7. For a parented child, emit `[:alchemy, :entity, :child, :restarted]` after a successful internal restart and `[:alchemy, :entity, :child, :gave_up]` when its limit is exceeded. Each uses measurements `%{count: 1}` and metadata `%{entity_id: child_id, container_id: parent_id, reason: final_failure_reason}`. Keep existing `[:alchemy, :entity, :failed]` metadata and action unchanged. A failed restart start that itself consumes the budget emits no false `:restarted`; give-up is emitted once. The notification event and telemetry are independent signals with no cross-process delivery-order guarantee. Rejected: counting a child's failure against the container's Branch or emitting a child restart event merely because a container's Contents was recreated.

**Settled S5 decision:** a child Server crash restarts the child's subtree inside its existing Branch, so the child Branch PID stays stable and the child Server PID changes. The container's Server and Contents, and the other child's Branch and Server, keep their PIDs. This preserves T32's Branch-owned restart window and temporary-child contract. The approved QA plan currently says S5 gets a new child Branch PID; qa is correcting that wording in `qa-plan.md`. Do not edit that file in T43's plan work.

**Test discipline:** Task 1 alone writes red tests for S1–S10 in `entity_container_test.exs` and fixtures/helpers, and runs the unchanged existing four-file suite as S11. Do not alter those four tests. Tests are `async: false`, use unique IDs and bounded status/monitor/message barriers rather than sleeps, detach the outermost container and any surviving nested attachments in `on_exit`, and detach uniquely named telemetry handlers. Capture stable PIDs after a synchronous round trip. Use `H.service_pids/0` for the bus, scheduler, listener and root assertions. Later tasks must not weaken the red assertions.

Run from the umbrella root after `bin/setup` (and load assigned `.env.worktree` values where the suite needs them): `mix test apps/alchemy_core/test/entity_container_test.exs`, the unchanged four-file S11 command in the QA plan, and finally `mix test`. Also run `mix compile --warnings-as-errors` and `mix format --check-formatted`. No port is hard-coded.

## Waves

Five sequential waves because tests define the contract, Branch/behaviour define the lifecycle, Contents consumes its give-up notice, the root/Server wire the APIs, and QA verifies the integrated tree. No two tasks share a wave, so no overlapping files are assigned concurrently.

### Task 1. Write failing container scenarios and fixtures
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/entity_container_test.exs, apps/alchemy_core/test/support/fixture_entities.ex, apps/alchemy_core/test/support/entity_helpers.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11

Add `ContainerEntity` with `container?/0` and a `handle_event/2` path that reports the `:child_failed` event to the test process. Reuse `RecordingEntity`, `CrashingEntity`, and `FixtureChild` where suitable; add a controllable child fixture only if the existing one cannot deterministically exceed its restart limit. Call not-yet-implemented API functions through `apply/3` so the test file compiles while red. Assert exact parent errors and no started child, Contents parentage and server listing, PID isolation at each restart boundary, final failure reason in the event, both telemetry events, four-level nesting, and cleanup. For S1 assert the root/default `:one_for_all` path keeps the root Branch PID stable while replacing its failed subtree. For S5 assert the failed child's Branch PID stays stable, its Server PID changes, and the container's Server and Contents plus the sibling's Branch and Server retain their PIDs. For S7 assert the given-up Branch is removed; for S8 assert a successful child restart keeps its Branch PID while give-up removes it. For S9 assert the container Branch and earlier helpers keep their PIDs, Contents and Server change PIDs, and the children under the old Contents are gone without rehydration. For S11 run the four existing test files unchanged and record the baseline. The red tests must include all S1–S10 assertions before runtime implementation begins.

### Task 2. Add container flag and Branch restart strategy
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy/entity.ex, apps/alchemy_core/lib/alchemy_core/entity/branch.ex
**Covers:** S1, S5, S6, S7, S8, S9, S11

Add the optional callback without rewriting `Alchemy.Entity`'s existing callbacks or moduledoc. Extend Branch state with resolved container flag, parent ID, and strategy. Add the reserved Contents spec between helpers and Server for containers. Implement suffix teardown/restart while retaining prefix PIDs and the existing per-Branch failure counter. Send the final give-up cause to Contents before exit and emit the parented child restart/give-up telemetry with the exact metadata above. Keep the no-parent default path byte-for-byte in behavior, including T32's first-start validation, readiness and existing failure telemetry. Do not touch any T42-owned file.

### Task 3. Implement the Contents child supervisor
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 2
**Files:** apps/alchemy_core/lib/alchemy_core/entity/contents.ex
**Covers:** S2, S5, S6, S7, S8, S9, S10

Register Contents under `{AlchemyCore.Entity.Contents, container_id}` only while alive. Start each child Branch linked, track ID, PID and shutdown behavior, and expose `children/1` as a synchronous, live list. On child `EXIT`, remove it without restarting it; on a correlated give-up, emit the `:child_failed` event after removal. Explicit termination removes the child without a failure event. Shutdown of Contents must synchronously stop all child Branches in reverse attach order and clear registrations. Do not rehydrate them after Contents is restarted; that belongs to F4. Preserve the container and sibling PIDs on a child's internal failure.

### Task 4. Wire parented attach, detach and Server listing
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 3
**Files:** apps/alchemy_core/lib/alchemy_core/entity_supervisor.ex, apps/alchemy_core/lib/alchemy_core/entity/server.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S9, S10, S11

Resolve the module/attach-option container flag before `start_child`; validate `parent:` against live Branch and Contents keys and route a parented `attach/4` through Contents. Preserve the existing root path and error-unwrapping behavior. Route `detach/1` using the Branch's stored parent ID. Add `Server.children/1` and `handle_call(:children, ...)` with the specified replies, without changing event callback delivery. Close the parent-death race by returning `{:parent_unavailable, id}` and ensuring an attach that returns an error leaves no Branch or address registration. Test the four-level chain and that Contents restart stays within the container Branch.

### Task 5. Verify the integrated contract
**Role:** qa
**Tier:** pool
**Wave:** 5
**Depends on:** 4
**Files:** none — verification only
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11

Run the new scenario file, the four unchanged S11 files, and `mix test`; verify those four files have no diff. Run compile and format checks. For S5 verify the child Branch PID is unchanged and its Server PID changes while the container's Server and Contents and the sibling's Branch and Server remain stable. For S1 verify the root Branch stays stable; for S7/S8 verify a child Branch stays stable through an internal restart and is removed on give-up; for S9 verify the container Branch stays stable while Contents and Server are replaced and old children are not rehydrated. Compare telemetry metadata, `:child_failed` payload, and cleanup with the contract above. Report any failure to the implementation owner; do not relax assertions to obtain a green suite.
