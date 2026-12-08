# Plan: Entity index and queries
**Status:** Approved
**Task:** T45 Entity index and queries (#45)
**PRD:** GitHub issue #45@db40763f48ef874f1e05d5870ae98a427cba082f

## Global constraints

Sources: issue #45 is the product source of truth. The approved `qa-plan.md` @ `34e758f` defines S1–S10. All scenarios are automated and none is user-facing. T45 has no `architecture.md` or `ux.md`. T42 and T43 are the format and runtime-contract references. This task adds a per-node, membership-only index, a query API, a Postgres fallback query and a helper that emits events to systems. It does not include component values in the index, multi-node indexing, component change events (#22), moving entities between containers, or rehydration.

**No setup assets.** This task needs no seed data, accounts, flags, config keys, external services, new migrations or ports. It uses only the existing `bin/setup`, the T42 `entities`/`entity_components` tables and the normal core application tree in ExUnit. No port is hard-coded; load `.env.worktree` values where the suite needs `DB_PORT`.

**Verified project facts (main @ db40763), not proposals:**

- `Alchemy.Entity.Components` is a pure struct API (`put/3`, `update/3` via `put/3`, `delete/2`, `restore/1`), with no knowledge of an entity ID or process. Entities keep it inside their opaque `entity_state`, so core cannot read component keys from server state.
- `AlchemyCore.Entity.Server.init/1` runs `module.init(attach_data)` inside the server process with `trap_exit`. `handle_call({:publish_ready, incarnation}, …)` registers `{AlchemyCore.Entity, id}` when the Branch publishes readiness (`branch.ex:348`). `terminate/2` delegates to `module.terminate/2` and runs on detach, restart teardown and callback raises, but not on kill. The Server has no `handle_info/2`.
- Before it starts children, `Branch` registers `{AlchemyCore.Entity.Branch, id}` with value `%{parent: parent_id | nil, container: boolean}` (`branch.ex:94`). `EntitySupervisor.detach/1` is synchronous.
- `Branch` gives `{:publish_ready, incarnation}` a 5 000 ms budget (`@publish_timeout`, `branch.ex:75`, used at `branch.ex:348`). On timeout it kills the server.
- `use GenServer` makes `handle_info/2` overridable. Its default logs an unexpected message and continues. The Server currently relies on that default for every message, including trapped `EXIT`s from linked non-parent processes.
- `EntitySupervisor.status/1` returns `:running`, `:restarting` or `:not_found`. `attach/4` accepts `max_restarts` (default 3).
- `EventBus.dispatch/2` returns `{:error, :nested_dispatch}` inside a handler; `emit/1` is the only way to submit from a handler and accepts `target: {:entity, id}`. The tick scheduler dispatches each `:system_tick` event to `{:scheduled_system, id}` from a task, so a system handler always runs inside a handled event.
- `AlchemyCore.TickSchedulerHelpers.tick/1` returns once the scheduler has re-armed its timer, not once the system's handler has finished. `await_completion/3,4` (`test/support/tick_clock.ex:237`) waits for the scheduler's completion-lag telemetry, which it emits after it consumes the dispatch task's result (`tick_scheduler.ex:707–726`).
- `AlchemyCore.Entity.Store` functions take `repo` as their first argument. `entity_components` stores `key` as `Atom.to_string/1` text, and `entities.parent_id` is a UUID.
- `test/supervision_order_test.exs` asserts the exact 11 top-level `AlchemyCore.Supervisor` children. `AlchemyCore.Registries` is a `:one_for_one` supervisor that currently holds only `AlchemyCore.Registry` and starts before `EntitySupervisor`.
- The sibling branch `feat/tasks-t44-entity-type-and-component-registration` (PR #75, merging before T45) adds `lib/alchemy/entity/spawn.ex`, appends `spawn/3` to `lib/alchemy/entity.ex`, and changes `plugin.ex`, `plugin/registration.ex`, `plugin_loader.ex`, `test/support/fixture_entities.ex`, `test/support/fixture_plugins.ex` and README line ~486. `Spawn` builds a `%Components{}` with `Components.put/3` **in the caller process**, then attaches the plugin's entity module with attach data `%{id: id, type: type_key, components: %Components{}, parent: parent}` (`spawn.ex` lines 62 and 224 on that branch). The plugin's `init/1` is plugin code, so T45 cannot rely on it calling anything.

**Design decisions** (each with the rejected alternative):

1. **Process and table ownership.** Add `AlchemyCore.Entity.IndexSupervisor` (`:rest_for_one`) as a second child of `AlchemyCore.Registries`, after `AlchemyCore.Registry`. It has two children. `AlchemyCore.Entity.Index.Tables` is a logic-free process that creates and owns two named `:public` ETS tables. `AlchemyCore.Entity.Index` is a GenServer that monitors entity servers and cleans up after them. Because the tables outlive an `Index` crash, a restarted `Index` re-monitors each `{id, pid}` in the owners table; a pid that is already dead gets an immediate `:noproc` `DOWN`, so its rows are cleaned up. It then sends `{:alchemy_entity_index, :reregister}` to every ready server in `AlchemyCore.Registry` that is not in the owners table, which also covers a `Tables` restart that wiped every row. The top-level child list stays unchanged, so `supervision_order_test.exs` stays green. Rejected: an `Index` that privately owns the tables, because every row would be lost when it crashed; an ETS `heir` set to a supervisor, because a supervisor cannot hand the table back; and a new top-level child, which would break the fixed-order test with no benefit.
2. **Tables and row shape.**
   - `:alchemy_entity_index` is an `ordered_set` with `read_concurrency` and `write_concurrency`. It stores 1-tuples only: forward rows `{{:component, key, id}}` and `{{:parent, parent_id, child_id}}`, and reverse rows `{{:entity, id, {:component, key}}}` and `{{:entity, id, {:parent, parent_id}}}`. The reverse rows support cleanup.
   - Queries read forward rows with partially bound key prefixes, which are efficient on an `ordered_set`.
   - No row contains a value field, so S10 can assert the row shape. A forward row and its reverse row are inserted together with one atomic `:ets.insert/2` list call.
   - `:alchemy_entity_index_owners` is a `set` of `{id, server_pid}`, and only `Index` writes it.
   - `Index.membership_table/0` returns the first table's name so tests can inspect it.
   - Rejected: storing the pid or component data in the membership rows, and keeping separate `bag` tables per relation, which would make atomic paired writes harder.
3. **Writer context and who writes rows.** Each entity's server writes its own rows through `AlchemyCore.Entity.Index` writer functions; those functions do nothing outside an entity context.
   - `Server.init/1` calls `Index.enter(id)` before `module.init/1`. This sets a process-dictionary context `%{id, phase: :pending, keys: MapSet, parent: nil}`.
   - **Spawned entities are indexed automatically.** Right after `Index.enter(id)` and before `module.init/1`, the server checks its attach data. If the attach data is a map whose `:components` value is a `%Alchemy.Entity.Components{}`, which is T44 `Spawn`'s shape, the server calls `Index.track_all(Map.keys(components.data))`. This seeds the pending key set. Writes that `init/1` then makes through `Components` apply on top of that set. Seeding before `init/1` rather than after it means a plugin that deletes a spawned key in `init/1` is not overridden. If `init/1` returns `{:stop, _}`, nothing has been registered, so nothing needs cleaning up. Plugins do not need to call anything.
   - `Components.put/3` (and so `update/3`), `delete/2` and `restore/1` call `Index.track_put(key)`, `Index.track_delete(key)` and `Index.track_all(keys)` respectively, after they compute the new struct. In `:pending` they only update the context key set. In `:live` they also write ETS directly from the server process.
   - **`track_all/1` replaces membership.** In `:pending` it replaces the context key set with `keys`. In `:live` it does three things: it computes the removed keys (old set minus new set) and the added keys (new set minus old set); it deletes the forward and reverse rows of each removed key; and it inserts the forward/reverse row pairs of each added key. Each pair is written with one `:ets.insert/2` list call. It then stores the new set in the context.
   - A new `Components.track/1` returns `{:ok, components}` unchanged and calls `Index.track_all(Map.keys(components.data))`. It reads the keys of the `data` map, not of the struct. It is for a struct that entity code builds outside the server, for example with a caller-side `Store.load`. Spawned entities do not need it.
   - **The context also records the parent.** `publish_ready` stores the parent it reads from the Branch Registry in the context's `parent` field (Decision 4). `Index.tracked/0` returns `{keys, parent}`, so every later `register/3`, including one on `:reregister`, passes the same parent.
   - Rows are written only once the server is ready, so a half-attached entity never appears in a query. This closes the qa-plan's S4 attach-window risk by construction.
   - Membership follows writes, not the struct an entity finally keeps. If a callback discards a struct it wrote, the index can still be wrong. One membership set exists per entity server. Both limits are documented.
   - Rejected: routing every write through a `GenServer.call` to `Index`, which would serialize all entities through one mailbox; having the server diff component keys after each callback, which is impossible because `entity_state` is opaque; and requiring plugins to call `Components.track/1` in `init/1`, because plugin code cannot be relied on.
4. **Registration, monitors and cleanup.**
   - In `handle_call({:publish_ready, …})`, after `Registry.register`, the server reads its parent from its Branch Registry value (`Registry.lookup(AlchemyCore.Registry, {AlchemyCore.Entity.Branch, id})`). It stores the parent in the writer context with `Index.track_parent/1`, then calls `Index.register(id, parent_id, keys)` with a 2 000 ms timeout. That leaves room within the Branch's 5 000 ms `publish_ready` budget for `Registry.register` and the rest of the call.
   - `Index` monitors the caller and atomically inserts its component rows and its parent row, if any. If `id` already has another owner, `Index` demonitors that owner with `:flush` and deletes its rows first. It then writes `{id, pid}` to the owners table, and the server switches its context to `:live`. Registering after `Registry.register` means every id a query returns is already addressable.
   - `Index` keeps its monitors in state as `%{id => {pid, monitor_ref}}`, plus `%{monitor_ref => id}` for `DOWN` lookup. A restarted `Index` rebuilds both maps from the owners table when it re-monitors.
   - Because `Index` installs the monitor before any live row exists, and a process's own ETS writes finish before it dies, `DOWN` always arrives after that pid's last write.
   - On `DOWN`, `Index` resolves the ref to `id`. It deletes the forward rows and then the reverse rows for `id`, and removes the owner, only if the owner still equals that pid. A late `DOWN` from an older incarnation is ignored. The pid check guards against stale incarnations even if a ref were somehow reused.
   - `Server.terminate/2` deletes its own rows before calling `module.terminate/2`, so the rows are gone even if that callback raises, and only while this pid is the owner. Rows are therefore already gone when a synchronous `detach/1`, a restart teardown or a raise-triggered exit returns, which is the sync point for S4, S5 and S6. A kill falls back to `DOWN`.
   - The server adds a single clause, `handle_info({:alchemy_entity_index, :reregister}, state)`. It calls `Index.register(id, parent, keys)` with the `{keys, parent}` from `Index.tracked/0`, so the parent row and `children_of/1` survive an `Index` or `Tables` restart. Every other message falls through to `def handle_info(msg, state), do: super(msg, state)`. That is the default `use GenServer` implementation, so behavior for trapped `EXIT`s and stray messages is unchanged. There is no catch-all that silently swallows messages.
   - If the `register` call exits, publication fails and the Branch handles it as a readiness failure.
   - `Index.track_parent(parent_id | nil)` sets the context parent. In `:live`, it also swaps the parent row pair: it deletes the old pair and inserts the new one. `publish_ready` uses it, and a future move API ("container change") will use it too. Today the parent changes only at attach and detach, and T45 adds no move.
   - Rejected: filtering every query result through `Process.alive?/1` (slower, and it still races); and relying only on `DOWN`, which would not make the synchronous `detach/1` sync point that S5 needs.
5. **Query API (`AlchemyCore.Entity.Index`).**
   - `with_component(key) :: [id]`.
   - `with_components([key, ...]) :: [id]` is a true intersection. It orders keys by `:ets.select_count/2` and scans the smallest set, then checks the other keys with `:ets.member/2`. An empty list raises `ArgumentError`, and a key that no entity has returns `[]`.
   - `children_of(parent_id) :: [id]` returns ready children only. This intentionally differs from T43's `EntitySupervisor.children/1`, which lists live Branches.
   - `owner(id) :: pid | nil` returns the index's current view of an id. Tests use it to confirm that a `DOWN` was processed (S6, S9).
   - `current_entity() :: id | nil` returns the writer context.
   - Results are ids only, in ETS term order. Callers must not depend on that order.
   - Rejected: returning component data (out of scope), and a single `query/1` DSL, which adds nothing for three query shapes.
6. **Postgres fallback (`AlchemyCore.Entity.Store.Query`, new file).** This is an explicit, repo-first API in the `Store` style, and the in-memory API never calls it.
   - `with_component(repo, key)` and `with_components(repo, keys)` run `SELECT entity_id::text FROM entity_components WHERE key = ANY($1) GROUP BY entity_id HAVING count(DISTINCT key) = $2 ORDER BY entity_id`, using string keys.
   - `children_of(repo, parent_id)` runs `SELECT id::text FROM entities WHERE parent_id = $1::text::uuid ORDER BY id`.
   - Each returns `{:ok, [id]} | {:error, {:db, exception}}`. A `children_of` id that is not a valid UUID returns `{:ok, []}`.
   - The results reflect the last save: transient components and unsaved writes are absent, and quarantined rows are included. All three limits are documented.
   - Rejected: adding these functions to T42's `store.ex`, which would mix persistence writes with reads; and merging the fallback into the index results automatically, since the issue requires the fallback to be explicit.
7. **Systems helper (`Alchemy.Systems`, new public module).**
   - `emit_matching(keys, attrs)` emits to every entity with all the listed component keys (one key or a list of keys).
   - `emit_children(container_id, attrs)` emits to each ready child of a container.
   - `emit_each(ids, attrs)` emits to each id in a list.
   - `with_components/1` and `children_of/1` delegate to `Index`.
   - `attrs` is a map, a keyword list, or a 1-arity function from id to attrs. The helper sets `target: {:entity, id}` and calls `AlchemyCore.EventBus.emit/1` only, never `dispatch`, so it is safe inside a `:scheduled_systems` or `:event_handlers` handler. Absent or restarting targets are dropped by the bus, as `emit/1` already documents.
   - If `attrs` supplies a `:target`, the helper raises `ArgumentError`.
   - It returns `{:ok, sent_ids}`, or `{:error, reason, sent_ids}` after the first `emit/1` error.
   - The module exposes no write functions. Its moduledoc states the rule: **a system never changes component data directly**. It queries, then emits an event, and each entity applies the change in its own `handle_event/2` through `Alchemy.Entity.Components`. The same rule appears in the `Alchemy.EventHandler` and `Alchemy.Entity.Components` moduledocs, the `AlchemyCore.Entity.Index` moduledoc and README. A caller that is not inside a handler may still `dispatch/2` to ids returned by `with_components/1`; the helper never does this.
   - Rejected: `dispatch` from the helper (it fails with `:nested_dispatch` inside every tick), and the name `Alchemy.System`, which is easily confused with Elixir's `System`.

**Sibling-branch (T44) notes:** T44 (PR #75) merges to main before T45, so T45 owns indexing spawned entities (Decision 3).

- **Rebase step.** Before Task 1 starts, the controller rebases this branch onto a main that contains T44. If T44 has not landed by then, Task 4 must rebase before it edits `server.ex`, and Task 1's spawn test step waits as described there. Task 6 always runs on a branch rebased onto main with T44.
- Do not edit `lib/alchemy/entity.ex`, `lib/alchemy/entity/spawn.ex`, `plugin.ex`, `plugin/registration.ex`, `plugin_loader.ex`, `test/support/fixture_entities.ex` or `test/support/fixture_plugins.ex`. The new fixtures go in a new `test/support/index_fixtures.ex`.
- The only shared file is `README.md`. T45 adds a new subsection under `## Entities` (lines ~27–70). T44 edits line ~486, so expect at most a trivial merge.
- T44's `Spawn` calls `Components.put/3` outside any entity context, so those writes are pure there. The server seeds membership from `attach_data.components` (Decision 3), so no change to `spawn.ex`, `SpawnEntity` or plugin code is needed.
- **Spawn test steps.** Task 1 adds two extra S1 cases, both spawning a transient type with `:health`.
  - The first asserts that a spawned entity appears in `Index.with_component(:health)`.
  - The second uses a type whose `init/1` deletes the seeded `:health` key through `Components.delete/2`. It asserts the entity is not indexed for `:health` once it is running, which proves that a delete during `init/1` is applied before registration.
  - Both call `Alchemy.Entity.Spawn.spawn/4` with an injected `registry:` and `repo: Alchemy.Repo`, as T44's `entity_spawn_test.exs` does. The registry is a private ETS table that the test process owns, filled from the `:entity_valid` fixture snapshot. Do not use `Alchemy.Entity.spawn/3`: it reads the production `PluginRegistry`, which does not contain the fixture types, so it returns `{:error, {:unknown_entity_type, _}}`.
  - These cases are not new qa-plan rows; they extend S1, because a spawned entity is a live entity. If the controller wants them tracked as their own scenario, the qa-plan needs a matching row (proposed S11).
  - Until T44 is on main, tag both `@tag :requires_t44` and `@tag skip: "PR #75 has not merged"`. `test_helper.exs` excludes no tags, so the `:requires_t44` tag alone would not skip them. Remove the `skip:` tag after the rebase.

**Known gap (from the qa-plan risk list):**

- No scenario crashes `Index` or `Tables` itself. Decision 1's re-monitor and re-register path, including parent preservation, is implemented and must be covered by a follow-up scenario. Task 6 records a manual probe in the meantime.
- The half-attached window in S4 is handled by design (Decision 3) but has no test.

**Test discipline:**

- Task 1 alone writes the red tests for S1–S10. Later tasks must not weaken those assertions.
- Tests are `async: false`. They use unique IDs and bounded barriers (synchronous `dispatch` round trips, `detach/1` returns, `status/1`/`await_running/1`, `await_completion/3` and `Index.owner/1` polling) instead of sleeps. They detach every attachment in `on_exit`.
- **S8 is green only when Tasks 4 and 5 are both in.** Task 5 depends on Task 4, so its developer can run S8 green before handing off.
- Tests call any API that is not implemented yet through `apply/3`, so the suite compiles while red.
- From the umbrella root, run `mix test apps/alchemy_core/test/entity_index_test.exs apps/alchemy_core/test/entity_index_fallback_test.exs apps/alchemy_core/test/entity_query_system_test.exs`, then `mix test`, `mix compile --warnings-as-errors` and `mix format --check-formatted`.

## Waves

There are five waves: red tests; the index runtime and the fallback query, in parallel; the server and component wiring; the systems helper and docs, which depend on that wiring so S8 can go green within Task 5; then QA. Tasks that share a wave are independent and do not touch the same files.

### Task 1. Write failing index, fallback and systems scenarios
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/entity_index_test.exs, apps/alchemy_core/test/entity_index_fallback_test.exs, apps/alchemy_core/test/entity_query_system_test.exs, apps/alchemy_core/test/support/index_fixtures.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10

**Fixtures.** In `index_fixtures.ex`, add the following:

- `IndexedEntity`. Its `init/1` takes `%{components: [{module, data}], parent?: …}` and applies each entry with `Components.put/3`. Its `handle_event/2` accepts `%{op: :put, module, data}`, `%{op: :delete, module}` and `%{op: :read}` payloads, applies them through `Components`, and replies with the current `Components.state/1`. A container variant returns `container?/0 = true`. Its `:components` attach value is a list, not a `%Components{}`, so it does not trigger spawn seeding.
- A `Mana` component (key `:mana`), reusing `AlchemyCore.ComponentFixtures.Health` for `:health`.
- `GuardedHealth` (key `:health`). Its `cast/1` sends `{:foreign_write, self()}` to a test pid stored in `:persistent_term` only when `AlchemyCore.Entity.Index.current_entity()` is `nil`, meaning the write is not happening in any entity server. It does not compare against one expected entity id, because several matching entities each cast in their own server.
- `RegenEntity`. Its `handle_event/2` handles `:regen` with `Components.update/3` and handles `:read`.
- A fixture system handler that only calls `Alchemy.Systems.emit_matching(:health, …)`.

Do not edit `fixture_entities.ex` or `fixture_plugins.ex` (T44 conflict).

**`entity_index_test.exs` (S1–S6, S9, S10).** Synchronize through `EventBus.dispatch/2` round trips to each entity.

- S1, S2: compare id sets as `MapSet`s. S2 also queries an unknown key and expects `[]`.
- S3: delete, then put again, querying after each round trip.
- S4: use `parent:` children, `detach/1` one child, and assert `children_of(container)` equals exactly the remaining child.
- S5: assert that both the component query and `children_of` exclude the entity right after `detach/1` returns.
- S6: attach with `max_restarts: 0`. If attach validation rejects `0`, use `max_restarts: 1` and crash twice. First confirm the rows exist (a query includes the id) so a vacuous pass is ruled out. Then crash the entity with a raising `handle_event` and poll `status/1` until it returns `:not_found`; with no restart budget it stays that way. Assert `Index.owner(id) == nil` and that the rows are absent. Then attach the same id again, wait for `:running`, and assert the rows are back. A second case keeps the default budget: crash once, `await_running/1` the new incarnation, and assert its rows are present and `owner(id)` is the new pid.
- S9: 50 entities, all attached with `max_restarts: 0`, so a kill is final and an id never comes back under a new incarnation. A task attaches entities, detaches a subset and kills a subset (`Process.exit(server, :kill)` to exercise the `DOWN` path). Meanwhile a sampler task records query results with a monotonic timestamp. A confirmer starts watching an id only after both of these hold: it has observed a non-nil `Index.owner(id)` for that id once the id is running, and the detach or kill for that id has been issued. From that point it records the first time `Index.owner(id) == nil`; that is the id's "confirmed exited" time. A `nil` owner before attach or before registration does not count. Assert that no sample taken after an id's confirmed time contains that id. After everything settles, build the expected set from the ids whose `EntitySupervisor.status/1` returns `:running`, and assert that the final query equals that set exactly. Do not ban an id merely because `owner(id)` changed: with a restart budget a new incarnation may legitimately own it, which is why this scenario uses a budget of 0.
- S10: assert the results are plain ids. Read `:ets.tab2list(Index.membership_table())` and assert that every row is a 1-tuple whose key matches the Decision 2 shapes and contains no `hp` value.

**`entity_index_fallback_test.exs` (S7).** Use `AlchemyCore.EntityStoreCase` and the T42 store's `insert/2` and `save/2` with `Health` and without attaching. Call `AlchemyCore.Entity.Store.Query.with_component(repo, :health)` through the same test repo, plus the `with_components/2` and `children_of/2` variants. Assert the id is present there and absent from `Index.with_component(:health)`.

**`entity_query_system_test.exs` (S8).** In `setup`, call `TickSchedulerHelpers.attach_telemetry/0`, or `/1`, before starting the scheduler; without it, `await_completion/3` never receives the completion-lag telemetry and times out. Subscribe the fixture system on the virtual clock (`AlchemyCore.TestTickClock` and `TickSchedulerHelpers`). Attach two `RegenEntity` with `GuardedHealth` and one without it. Drive one eligible tick with `tick/1`, then call `await_completion(ctx, system_id, 1)` so the handler, and therefore every `emit/1`, has finished. Only then do the `:read` checks. Each check is a `dispatch` to the same `{:entity, id}` route; the bus orders events per target route, so the check is queued behind the emitted `:regen`. Assert the following:

- Both matching entities' `:read` round trips show the change.
- The non-matching entity is unchanged.
- No `{:foreign_write, _}` message arrives.
- The helper returned `{:ok, ids}` without `:nested_dispatch`.

**Spawn test steps (extra S1 cases).** Add the two spawned-entity cases from the T44 notes to `entity_index_test.exs`. Build the setup the way T44's `entity_spawn_test.exs` does:

1. Check out the `Alchemy.Repo` sandbox.
2. Load the `:entity_valid` fixture plugin with `TestFixtures.load/1`.
3. Pass it to `PluginLoader.load/1`, through `apply/3`.
4. Insert its registrations into a private named public ETS table that the test process owns.
5. Call `Alchemy.Entity.Spawn.spawn/4`, through `apply/3`, with `type_key = TestFixtures.module(:entity_valid).transient_key()`, components `%{health: %{hp: 10}}` and opts `[registry: table, repo: Alchemy.Repo]`.

Steps 2 and 3 reuse T44's fixture plugin unchanged; do not edit `fixture_plugins.ex`. For the second case, add a `DroppingSpawnEntity` fixture to `index_fixtures.ex`. Its `init/1` takes the attach data's `%Components{}`, calls `Components.delete(components, Health)` and keeps the result. Insert a copy of the transient type's registration into the private table under a new key, with `module: DroppingSpawnEntity`. Spawn that type, wait for `status/1 == :running`, and assert the id is absent from `Index.with_component(:health)`. Detach spawned ids in `on_exit`. Until T44 is on main, tag both cases `@tag :requires_t44` and `@tag skip: "PR #75 has not merged"`.

Every new assertion must fail on main before the runtime tasks begin.

### Task 2. Build the Entity.Index runtime and query API
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy_core/entity/index.ex, apps/alchemy_core/lib/alchemy_core/entity/index/tables.ex, apps/alchemy_core/lib/alchemy_core/entity/index/supervisor.ex, apps/alchemy_core/lib/alchemy_core/registries.ex
**Covers:** S1, S2, S4, S5, S6, S9, S10

**Supervision and tables.** Implement Decisions 1, 2, 4 and 5.

- Append `AlchemyCore.Entity.IndexSupervisor` (`:rest_for_one`: `Tables`, then `Index`) to `AlchemyCore.Registries` after the `Registry` child. Update its placeholder moduledoc.
- `Tables.init/1` creates both named public tables and does nothing else.

**`Index` GenServer.**

- State is `%{owners: %{id => {pid, ref}}, refs: %{ref => id}}`. `init/1` re-monitors every `{id, pid}` in the owners table, rebuilds both maps as it does so, and then sends `:reregister` to ready servers that are missing from the table.
- `register/3` is a call. Callers use a 2 000 ms timeout, which fits within Branch's 5 000 ms `publish_ready` budget. It demonitors any previous owner with `:flush`, deletes the previous rows, monitors the caller, inserts the rows atomically, including the parent pair when the parent is not `nil`, and writes the owner.
- On `DOWN`, it looks the ref up to find the id and cleans up only if the owner still matches the pid.

**Process-context writer functions.** All are `@doc false` except `current_entity/0`: `enter/1`, `track_put/1`, `track_delete/1`, `track_all/1` (replace semantics, Decision 3), `track_parent/1` (sets the context parent and, in `:live`, swaps the parent row pair), `mark_live/0`, `tracked/0` (returns `{keys, parent}`) and `unregister_self/0`. They do nothing outside an entity context. In `:live`, they write forward and reverse rows with one `:ets.insert/2` list call.

**Queries.** Implement `with_component/1`, `with_components/1` (intersection starting from the smallest set; `[]` raises `ArgumentError`), `children_of/1`, `owner/1` and `membership_table/0`.

**Moduledoc.** Cover membership only, the row shapes, the pending-to-live lifecycle, spawn seeding, the cleanup sync points (terminate versus `DOWN`), the qualifier that a query racing an unprocessed `DOWN` may still return an id, the single-node scope, and the rule that a system never changes component data directly.

Keep `supervision_order_test.exs` unchanged and green.

### Task 3. Add the Postgres fallback query
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy_core/entity/store/query.ex
**Covers:** S7

Implement Decision 6 as `AlchemyCore.Entity.Store.Query`: `with_component/2`, `with_components/2` and `children_of/2`. Each takes `repo` first, uses `repo.query/2` with the parameterized SQL above, converts keys with `Atom.to_string/1`, and returns `{:ok, ids}` or `{:error, {:db, exception}}`. `with_components(repo, [])` raises `ArgumentError`. An invalid UUID for `children_of` returns `{:ok, []}`, cast with `Ecto.UUID.cast/1`.

The moduledoc must state the following:

- The fallback is explicit and never consulted by `Entity.Index`.
- Results reflect the last save: transient components and unsaved writes are not included.
- Quarantined entities are included.
- To read component values, ask the entity or load it.

Do not edit `store.ex`.

### Task 4. Wire entity servers and Components into the index
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 2
**Files:** apps/alchemy_core/lib/alchemy_core/entity/server.ex, apps/alchemy_core/lib/alchemy/entity/components.ex
**Covers:** S1, S2, S3, S4, S5, S6, S9, S10

**Rebase first.** Before editing `server.ex`, make sure the branch is rebased onto a main that contains T44 (PR #75); if it is not, rebase it now. T44 does not edit `server.ex` or `components.ex`, but the spawn auto-tracking and the extra S1 spawn cases need T44's attach-data shape, `Alchemy.Entity.Spawn.spawn/4` (called with an injected `registry:` and `repo: Alchemy.Repo`) and its `:entity_valid` fixture plugin. After the rebase, remove the `@tag skip: "PR #75 has not merged"` lines from both `:requires_t44` cases.

**Server.**

- In `init/1`, call `Index.enter(id)`. Then, if `attach_data` is a map whose `:components` value is a `%Alchemy.Entity.Components{}`, call `Index.track_all(Map.keys(components.data))`. Do both before `module.init/1`.
- In the `{:publish_ready, …}` handler, after `Registry.register`, read the parent from `Registry.lookup(AlchemyCore.Registry, {AlchemyCore.Entity.Branch, id})` and call `Index.track_parent(parent)`. Then, with `{keys, parent} = Index.tracked()`, call `Index.register(id, parent, keys)` with a 2 000 ms timeout, followed by `Index.mark_live()`.
- Add exactly one new clause, `handle_info({:alchemy_entity_index, :reregister}, state)`, which re-registers using `Index.tracked/0`, so the parent is preserved. Follow it with `def handle_info(msg, state), do: super(msg, state)` so every other message, including trapped `EXIT`s, keeps today's default `use GenServer` behavior.
- In `terminate/2`, call `Index.unregister_self()` before `module.terminate/2`, so the rows are removed even if that callback raises.
- Keep the `start_link` tuple, readiness and event handling unchanged.
- Document index registration, spawn seeding and cleanup in the Server moduledoc.

**Components.**

- After computing the new struct, `put/3` (and therefore `update/3`) calls `Index.track_put(key)`.
- `delete/2` calls `Index.track_delete(key)`, but only when it actually changed state.
- `restore/1` calls `Index.track_all(keys)`.
- Add `track/1`, which calls `Index.track_all(Map.keys(components.data))` and returns `{:ok, components}`.
- On a cast error, the struct is unchanged and nothing is tracked.

Document in the moduledoc:

- These writes update the calling entity's index membership only from inside its own server.
- Outside a server, as with T44's `Spawn` or the store, they are pure.
- `track/1` is for a struct that entity code builds elsewhere. Spawned entities are seeded automatically from `attach_data.components`.
- Membership follows writes.
- A system never changes component data directly.

Existing `entity_components_test.exs` and `entity_store_test.exs` must stay green unchanged, because they run outside any entity context. T44's `entity_spawn_test.exs` must also stay green. Do not touch `entity.ex`, `spawn.ex` or `branch.ex`.

### Task 5. Add the Alchemy.Systems helper and document the rule
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 2, 4
**Files:** apps/alchemy_core/lib/alchemy/systems.ex, apps/alchemy_core/lib/alchemy/event_handler.ex, README.md
**Covers:** S8

**`Alchemy.Systems`.** Implement Decision 7:

- `emit_matching/2`, which accepts one key or a list of keys.
- `emit_children/2` and `emit_each/2`.
- Delegating `with_components/1` and `children_of/1`.

For each id, build `Map.put(attrs_for(id), :target, {:entity, id})` and call `EventBus.emit/1` only. A caller-supplied `:target` raises `ArgumentError`. Return `{:ok, sent}` or `{:error, reason, sent}`. The module has no function that writes components. Its moduledoc includes a `:scheduled_systems` example and states the rule in bold: **a system never changes component data directly**. It also states that `dispatch` is not used, because handlers cannot nest dispatch.

**`Alchemy.EventHandler`.** Add a short paragraph with the rule and a pointer to `Alchemy.Systems`.

**README.** Add an "Entity index and queries" subsection under `## Entities` covering the following: the index scope (membership only, single node, ready entities only, spawned entities seeded automatically), the query functions, the explicit `Store.Query` fallback, the helper, and the rule. Do not touch the plugin registration paragraph near line 486 (T44).

S8 must pass at the end of this task: Task 4 is already in.

### Task 6. Verify the integrated contract
**Role:** qa
**Tier:** pool
**Wave:** 5
**Depends on:** 3, 4, 5
**Files:** none — verification only
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10

Run the three new test files, then `mix test`, `mix compile --warnings-as-errors` and `mix format --check-formatted`. Check the following:

- `supervision_order_test.exs`, `entity_components_test.exs`, `entity_store_test.exs`, T44's `entity_spawn_test.exs` and the T43 container tests pass unchanged.
- The branch is rebased onto a main that contains T44, and no T44-owned file appears in `git diff main`.
- Both spawn cases in `entity_index_test.exs`, indexed and deleted-in-`init/1`, run and pass. No `skip:` tag remains.
- After an `Index` restart, a parented entity's `children_of/1` membership is restored (manual probe: `Process.exit(Process.whereis(AlchemyCore.Entity.Index), :kill)` in an IEx or test session). Record the result as follow-up evidence, because no scenario covers it.
- The membership rows match the Decision 2 shapes.
- `Alchemy.Systems` calls only `EventBus.emit/1`.
- The rule appears in the `Alchemy.Systems`, `Alchemy.EventHandler`, `Alchemy.Entity.Components` and `AlchemyCore.Entity.Index` moduledocs and in README.
- S9 is stable over five repeated runs (`mix test … --seed` varied).

Report any failure to the task's implementation owner. Do not relax assertions to get a green suite.
