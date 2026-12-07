# Plan: Entity type and component registration
**Status:** Draft
**Task:** T44 Entity type and component registration (#44)
**PRD:** GitHub issue #44@c924524

## Global constraints

Source of truth: issue #44 (supplied by the controller after GitHub DNS failed), issue #21 architecture-proposal comment section 4 (also supplied by the controller), and the approved `qa-plan.md` @ `b961c1a` (S1–S17). No UX document or architecture.md exists. This is an in-process plugin and entity API, not a user-visible flow; no seed data, test accounts, flags, sign-off environment, or new setup assets are needed. Use existing `bin/setup`; read ports only from `.env.worktree`. Out of scope: boot loading, rehydration, quarantine, commands, and wider #24. Task 1 alone writes failing automated tests for **all S1–S16**. Later tasks must preserve their assertions; S17 is a manual documentation review in the implementation task.

Verified facts: `Alchemy.Plugin.contract_version/0` is **1**, and `Registration.types/0` includes `:entity_types` but not `:components`. `PluginLoader` currently validates event handlers and scheduled systems but gives entity types no semantic checks; its existing duplicate `{type, key}` path can handle components once the type is admitted. `PluginRegistry.fetch/2` reads the installed registry, while `PluginLoader.load/1` only returns a snapshot. `Alchemy.Entity.required_callbacks/0` lists `init/1`, `handle_event/2`, `terminate/2`. `Alchemy.Component` requires `key/0`, `schema_version/0`, `persistence/0`, `cast/1`, `upgrade/2`. `EntitySupervisor.attach/4` presently supports `max_restarts` and `max_seconds`, with root attachment only. `Entity.Store.insert/2` generates a UUIDv7 id and inserts an empty row; `save/2` writes dirty durable components in its own transaction. `Components.put/3` calls `cast/1`. The fixture plugin currently has no registrations. `TestFixtures`, `TestPluginStartup`, `EntityStoreCase`, and `ComponentFixtures` are reusable test support.

Architectural decisions and assumptions to test:

- Use seven registration types and bump the manifest and registration contract from **1 to 2**. Reject old literal version 1. `:components` key is a non-nil atom equal to its module's `key/0`; the module must export all `Alchemy.Component` callbacks, return a positive schema version and `:durable | :transient` persistence. Catch callback errors during startup validation and return `%PluginLoader.Error{reason: {:invalid_component, detail}, plugins: [owner], key: key}` rather than crashing the loader. Existing duplicate-key detection names both owners and the key; do not add a second duplicate detector.
- An entity type key is exactly `{owner, name}` with atom `name` and `owner` equal to the manifest ID. Its module exports the required `Alchemy.Entity` callbacks. Metadata is a map admitting only `container`, `components`, `persistence`, `restart`; `persistence` is required, `container` defaults to `false`, `components` to `[]`, and `restart` to `{3, 5}`. `components` is a proper list of unique component keys; `restart` contains two non-negative integers. Any invalid field returns `{:invalid_entity_type, detail}` with plugin and key in `PluginLoader.Error`. After all manifests are collected, validate each default component reference against the complete components registry so plugin order does not matter. An unknown reference must name both the entity type and component key. This required/default distinction is an architectural assumption to verify against the source issue if its full body becomes reachable.
- `Alchemy.Entity.Spawn.spawn/3` owns the implementation; the public `Alchemy.Entity.spawn/3` is a one-line delegate in a **final isolated task** touching T43-owned `entity.ex`. The exact issue API and QA calls require that delegate; a public `Alchemy.Entities.spawn/3` alone would leave the specified entry point absent. Do not edit `entity.ex`, `entity/branch.ex`, `entity/contents.ex`, `entity_supervisor.ex`, or `entity/server.ex` in any other task. Land/rebase the delegate after T43's changes to `entity.ex` so the edit is one line and conflict review is explicit.
- Spawn accepts a registered `{owner, name}` type key, `parent` (nil for root), and a map of component-key to raw map. Resolve all component modules from the registry, merge default keys with supplied values (supplied values win), and cast **every** chosen component before generating/persisting an entity. A default key without supplied data receives `%{}` and may fail its component's `cast/1`; this avoids inventing component defaults outside the manifest contract. Unknown type is `{:error, {:unknown_entity_type, type_key}}`; unknown supplied/default component is `{:error, {:unknown_component, type_key, key}}`; cast failure is `{:error, {:component_cast, key, reason}}`. No id, branch, or row is created on these failures.
- For a durable type, run `Store.insert/2` and `Store.save/2` inside one outer repo transaction, using the generated id and cast component state; then call `EntitySupervisor.attach/4`. If attach fails, roll back the outer transaction. If commit fails after a successful attach, detach the branch before returning an error. This order is **cast all → insert entity and component rows transactionally → attach → commit**, with compensation for commit failure. Do not persist a transient type, even when it carries a durable component. Store `{owner, name}` as `owner_plugin = Atom.to_string(owner)` and `type = Atom.to_string(name)`; component keys use the store's string representation. Pass attach data `%{id: id, type: type_key, components: cast_state, parent: parent}` so fixture entity `init/1` can expose merged state. Reuse `Components.put/3` and `Store.save/2`; do not add a migration or second persistence path. Test this assumption against S12–S15 and the store's transaction nesting.
- Root attachment passes `max_restarts` and `max_seconds` from metadata. On **current main**, omit `parent:` when parent is nil and omit `container:` for `false`; a `container: true` root type is stored as metadata but attaches as an ordinary root entity until T43 is available. Detect T43's API with `function_exported?(EntitySupervisor, :children, 1)` before passing `container: true` or non-nil `parent:` through its documented `attach/4` options; if a non-nil parent is requested before T43, return an explicit `{:error, {:parent_unavailable, parent}}` without attaching at root. Propagate T43's `{:invalid_option, {:container, value}}`, `{:parent_not_found, id}`, `{:parent_not_container, id}`, and `{:parent_unavailable, id}` errors. Parent attachment and container supervision are T43 behavior, not a new T44 supervisor implementation. S12/S13 require nil-parent root spawn to work before T43 merges; do not make the root path depend on `Contents`.
- Plugin validation happens before `TcpListener` starts. S7 must use `TestPluginStartup.with_peer/2` and assert failed application start plus absent listener, rather than inferring startup safety from a direct loader call. No new runtime config, default port, or supervision child is needed.

## Waves

Five sequential waves: red scenarios; registration, version and fixture contract; spawn implementation; isolated public delegate after T43 coordination; QA. No tasks share a wave, so no concurrent file ownership is implied.

### Task 1. Write failing registration and spawn scenarios
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/entity_type_registration_test.exs, apps/alchemy_core/test/component_registration_test.exs, apps/alchemy_core/test/entity_spawn_test.exs, apps/alchemy_core/test/plugin_loader_contract_version_test.exs, apps/alchemy_fixture_plugin/test/registration_test.exs, apps/alchemy_core/test/support/fixture_plugins.ex, apps/alchemy_core/test/support/fixture_entities.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13, S14, S15, S16

Add the complete red assertions before implementation. Use `TestFixtures` for plugin manifests, `TestPluginStartup.with_peer/2` for S7, `EntityStoreCase.start_repo!/0` for spawn persistence, and existing `ComponentFixtures.Health` for valid/invalid casts. Add only the fixture entity modules needed to read attach data; avoid editing T43-owned files. Use `apply/3` where the missing `spawn/3` would otherwise prevent tests from compiling. S11 hardcodes old version `1`; S16 expects `2`. S12 checks UUIDv7, root address, entity owner/type row, component row and merged live state. S13 checks live transient entity and zero rows. S14/S15 check unchanged row counts and no new branch. S8's failure text/term names both keys, S9 names plugin and component key, and S10 names both plugin IDs. Run the focused files once to record the expected failures; do not weaken assertions later.

### Task 2. Validate registrations and publish contract version 2
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy/plugin.ex, apps/alchemy_core/lib/alchemy/plugin/registration.ex, apps/alchemy_core/lib/alchemy_core/plugin_loader.ex, apps/alchemy_fixture_plugin/lib/alchemy_fixture_plugin/manifest.ex, apps/alchemy_fixture_plugin/lib/alchemy_fixture_plugin/entity.ex, apps/alchemy_fixture_plugin/lib/alchemy_fixture_plugin/health.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S16, S17

Admit `:components`, bump `contract_version/0` to 2, and add entity/component validation to the existing loader path. Perform the cross-registration reference check after collecting all manifests and before publishing the snapshot; retain the existing duplicate-key path. Give `%PluginLoader.Error{}` useful reasons, plugin IDs, keys and messages. Add a fixture plugin entity and Health component, and register them in its manifest at version 2. Update `Alchemy.Plugin`, `Alchemy.Plugin.Registration`, and fixture manifest moduledocs with the exact metadata and component contract; manually review them for S17. Keep `PluginRegistry.fetch/2` semantics. Do not alter the listener startup order or introduce new registration storage.

### Task 3. Implement transactional spawn in a new module
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 2
**Files:** apps/alchemy_core/lib/alchemy/entity/spawn.ex
**Covers:** S12, S13, S14, S15

Implement `Alchemy.Entity.Spawn.spawn/3` using registry lookups, `Alchemy.Entity.Components`, `AlchemyCore.Entity.Store` (whose `insert/2` generates the UUIDv7 id), and `AlchemyCore.EntitySupervisor.attach/4`. Cast first; write durable snapshots in an outer transaction; attach before commit; roll back on attach error and detach on post-attach commit error. Pass restart limits to attach. Ensure nil-parent root attach works on current main, with the T43 option handoff described above. Document the input, attach-data, error and persistence invariants in the module. No schema, migration, server or supervisor changes.

### Task 4. Expose the issue's public spawn API
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 3
**Files:** apps/alchemy_core/lib/alchemy/entity.ex
**Covers:** S12, S13, S14, S15

After T43's `entity.ex` work is available, add only `defdelegate spawn(type_key, parent, components), to: Alchemy.Entity.Spawn` and a short `@doc`/`@spec` for the public API. This is the **only T44 task allowed to touch a T43-owned file**. If T43 has not merged, coordinate the one-line edit with its owner and preserve both changes during rebase. Run the direct `Alchemy.Entity.spawn/3` scenarios after this task; keep the issue's exact API.

### Task 5. Verify the integrated contract
**Role:** qa
**Tier:** pool
**Wave:** 5
**Depends on:** 4
**Files:** none — verification only
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13, S14, S15, S16, S17

Run focused S1–S16 tests, `mix test`, `mix compile --warnings-as-errors`, and `mix format --check-formatted` from the umbrella root, using assigned `.env.worktree` ports. Review S17 moduledocs against implemented validation. Check the diff for accidental T43-owned edits, verify S7 listener remains absent, and inspect durable rollback plus transient no-row behavior. Report any failure for correction; do not change the tests to make a failure pass.
