# Plan: Plugin loader: everything is a plugin
**Status:** Approved
**Task:** T2 Plugin loader: everything is a plugin (#2)
**PRD:** GitHub issue #2@be1f282

## Global constraints

Source of truth: issue #2, the “Architecture proposal” comment on issue #28 (“Repository and startup” and “Plugin contract and interfaces”), and approved `qa-plan.md` @ `c1f3709`. S1–S8 are automated and not user-facing; no UX document or sign-off accounts are needed. Verified on this worktree: `AlchemyRuntime.plugins/0` reads the explicit `:alchemy_runtime, :plugins` list; `AlchemyCore.PluginSupervisor` currently raises for every non-empty list; `AlchemyCore.TcpListener` is a placeholder `GenServer` that opens no socket; and the core supervisor starts the plugin stage before the listener. These are project facts, not proposed behavior.

The configured list contains OTP application atoms. A plugin package declares `:alchemy_core` in `extra_applications`, but OTP start order does not discover, select, or register plugins. Do not scan modules or loaded applications. No hot loading: additions and removals require a release change. Keep game rules, protocol/event/tick/entity execution semantics, Phoenix integration, and migrations outside this task.

`Alchemy.Plugin` owns a real core contract-version constant and a versioned behaviour. Event subscription metadata may declare filters and execution mode, but dispatch belongs to #30. Reject duplicate plugin IDs and malformed manifest data as startup errors. Keep core free of compile-time dependencies on game plugins. The frozen API is in Contract below.

Resolve the configured manifests, validate *all* contracts and dependencies, topologically order them, and build registry state before the listener stage starts. A failed validation names the relevant plugin IDs and key/version where applicable and aborts startup. With an empty list, retain the existing infrastructure-only boot. A repeatedly crashing plugin worker must exhaust its own subtree's restart budget without bringing down `AlchemyCore.Supervisor` or `AlchemyCore.TcpListener`. Registry lookup is read-only after boot; runtime mutation and hot reload are out of scope.

Task 1 alone writes failing tests for all S1–S8, test-only fixture modules under `apps/alchemy_core/test/support/`, and the `:test` `elixirc_paths` change in `apps/alchemy_core/mix.exs`. Full-boot tests use a fresh BEAM through `:peer`, preserving production process names without disturbing the already-booted test application. Test the placeholder listener's registration/liveness for S5/S7; revisit socket assertions when #3 replaces it. Assert that reversing configured order does not change S1's dependency result. Do not weaken these tests in later tasks.

From the umbrella root, run `bin/setup`, then `set -a; . ./.env.worktree; set +a; mix test`. Also run `mix compile --warnings-as-errors` and `mix format`. `.env.worktree` supplies the assigned `DB_PORT`; never hard-code a port. After Task 1 the new scenario tests must be red; later tasks run the focused files they make green; final validation runs the full suite. Preserve the T29 startup order and existing empty-plugin behavior. No code or test edits are part of this plan-writing task.

## Contract

This API is fixed before Task 1 writes tests:

- Each configured plugin is an OTP application atom. Its application environment key `:plugin_manifest` names a module implementing `Alchemy.Plugin`. The behaviour has one callback, `manifest/0`, returning `%Alchemy.Plugin.Manifest{id: atom, version: String.t, requires: [atom], contract_version: pos_integer, registrations: [...], children: []}`; `children` defaults to `[]`.
- `Alchemy.Plugin.contract_version/0` returns a positive integer. A manifest is compatible only when its contract version equals that constant.
- A registration is `%Alchemy.Plugin.Registration{type: atom, key: term, owner: atom, module: module, contract_version: pos_integer, metadata: term}`. The six supported `type` atoms are `:protocol_handlers`, `:entity_types`, `:commands`, `:rulesets`, `:event_handlers`, and `:scheduled_systems`; commands include aliases and event handlers include subscriptions. Event filters and execution mode are stored in `metadata`, not executed here. Registration owner must match the manifest ID.
- `AlchemyCore.PluginLoader.load(apps :: [atom]) :: {:ok, %{ids: [atom], registrations: [...], children: [...]}} | {:error, %AlchemyCore.PluginLoader.Error{reason: reason, plugins: [atom], key: term}}`. The result's `children` retain their plugin IDs for per-plugin supervision. `PluginSupervisor` passes `Application.get_env(:alchemy_runtime, :plugins, [])` to `load/1`; core never calls `AlchemyRuntime` or depends on that application.
- `AlchemyCore.PluginRegistry.fetch(type, key) :: {:ok, registration} | :error`; `fetch(type, key, table_name)` permits an explicitly selected table. The production table name is the default. A missing table returns `:error`, never an ETS exception.
- No replacement policy exists in v1. Duplicate `(type, key)` and duplicate plugin IDs are errors, never last-wins.

Loader discovery calls `Application.load/1` for each configured application atom. `{:error, {:already_loaded, _}}` counts as success; a missing `.app` returns an error naming that atom. It never calls `Application.ensure_all_started/1` on plugin applications. Dependency order uses Kahn's algorithm with configured order as the tie-break for simultaneously ready plugins. The loader validates a complete in-memory snapshot before any registry installation or worker start.

`PluginSupervisor.init/1` always creates a `:protected` named ETS table, including when the plugin list is empty. Its table name comes from start options, with one production default; only that owner process writes to it. Validation and snapshot construction finish before it inserts any entry. Do not use `AlchemyCore.Registry`, `:persistent_term`, or a new root child for plugin registrations. Preserve the ten root child IDs asserted by `supervision_order_test.exs` and the release smoke test.

## Waves

Four sequential waves keep the red test contract, registry API, validation, and supervision integration independently reviewable. Each wave depends on the previous one; overlapping production files are therefore never edited by parallel tasks.

### Task 1. Write failing plugin scenarios and fixtures
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/mix.exs, apps/alchemy_core/test/support/fixture_plugins.ex, apps/alchemy_core/test/support/plugin_startup.ex, apps/alchemy_core/test/plugin_loader_order_test.exs, apps/alchemy_core/test/plugin_loader_missing_dependency_test.exs, apps/alchemy_core/test/plugin_loader_cycle_test.exs, apps/alchemy_core/test/plugin_loader_duplicate_key_test.exs, apps/alchemy_core/test/plugin_loader_contract_version_test.exs, apps/alchemy_core/test/plugin_loader_validation_test.exs, apps/alchemy_core/test/plugin_registries_test.exs, apps/alchemy_core/test/plugin_supervisor_crash_test.exs, apps/alchemy_core/test/plugin_loader_unlisted_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8

Add `elixirc_paths` so `test/support` compiles only in `:test`. Code fixtures against Contract, including duplicate-ID and malformed-manifest cases in `plugin_loader_validation_test.exs`. The test/support helper starts a fresh, non-distributed BEAM with `:peer.start_link(%{connection: :standard_io, args: [~c"-pa" | paths]})`, passing the compiled code paths and DB environment. A raw peer never evaluates `config.exs` or `runtime.exs`: before starting core, load its app spec and copy the parent's evaluated application environment into the peer for `:alchemy_core`, `:alchemy_runtime`, and every other app whose configuration the boot needs (for example `:peer.call(peer, Application, :put_all_env, [[alchemy_core: Application.get_all_env(:alchemy_core), ...]])`). Then load fixture apps from in-memory `{:application, name, [env: [plugin_manifest: Mod], ...]}` specs, set `:alchemy_runtime, :plugins` in the peer, call `Application.ensure_all_started(:alchemy_core)`, and report the startup result and `Process.whereis(AlchemyCore.TcpListener)`; the parent always closes the peer. Use peers for S2–S5, S7, and full-boot assertions in S1/S6/S8. Production process names remain unchanged. Also call `AlchemyCore.PluginLoader.load/1` directly for loader-level assertions, so Task 3 has tests it can turn green. Keep tests deterministic and non-async where shared state is touched.

Assert each QA scenario precisely: S1 checks A before B for `[B, A]` and the same result for `[A, B]`; S2/S3 name the missing ID or both cycle IDs; S4 names both owners and the conflicting key. S5 uses `Alchemy.Plugin`'s real version constant, unwraps the `Application.ensure_all_started/1` failure from `{:alchemy_core, {{:shutdown, ...}, _}}`, and asserts `{:failed_to_start_child, AlchemyCore.PluginSupervisor, _}` as well as no registered listener. That identifies the failing stage; a nil `whereis` alone cannot prove the listener was never started. S6 looks up each typed registration and checks owner and module.

For S7, the fixture worker's first start is clean. A test/support observer function invoked with `:peer.call` runs *inside the peer*: it records the `PluginSupervisor`, `AlchemyCore.Supervisor`, and `TcpListener` pids, monitors the per-plugin subtree, enables a peer-local app-env flag or sends a trigger, then waits for `{:DOWN, ...}` with a bounded receive and returns the result and current pids. The trigger causes the running worker to crash; subsequent restarts see the flag and return `{:ok, state, {:continue, :crash}}`, exhausting the subtree's restart limit. The parent asserts the observer saw `:DOWN` and all three core pids are unchanged and alive, without sleeps or attempting to monitor peer pids from the parent. A worker failing on its first start must abort boot. S8 loads an unlisted application whose `:plugin_manifest` and module are loaded, yet its keys remain absent from every registry. Direct loader tests also reject duplicate plugin IDs and malformed manifests. The suite is expected to fail on the current non-empty-list stub.

### Task 2. Define the plugin contract and typed registries
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy/plugin.ex, apps/alchemy_core/lib/alchemy/plugin/manifest.ex, apps/alchemy_core/lib/alchemy/plugin/registration.ex, apps/alchemy_core/lib/alchemy_core/plugin_registry.ex
**Covers:** S6, S8

Implement the frozen Contract: one `manifest/0` callback, two structs, `Alchemy.Plugin.contract_version/0`, and `PluginRegistry.fetch/2` plus `fetch/3`. Define the six type atoms and document metadata storage and the fixed `:plugin_manifest` environment key. `PluginRegistry` reads the named ETS table; it does not create or own it, and returns `:error` when the table is absent. Keep `AlchemyCore.Registries` and its existing unique Registry untouched because T29 tests depend on them. Do not give a registration type execution semantics or introduce a game-specific dependency.

S6/S8 lookup contracts now exist; their complete startup assertions remain red until loading is integrated. Document that replacement is unsupported in v1.

### Task 3. Validate and order explicit manifests
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2
**Files:** apps/alchemy_core/lib/alchemy_core/plugin_loader.ex
**Covers:** S1, S2, S3, S4, S5, S8

Implement `PluginLoader.load/1` exactly as in Contract, taking the configured app atoms as an argument. Call `Application.load/1` for each atom, accept `{:error, {:already_loaded, _}}`, and return an error naming an app whose `.app` is missing. Read `:plugin_manifest` only from configured apps; never start plugin applications with `ensure_all_started` or scan loaded apps/modules. Call the manifest's sole `manifest/0` callback. Reject missing or invalid manifests, duplicate IDs, unconfigured required IDs, dependency cycles, incompatible core contract versions, and duplicate `(registry type, key)` with `%AlchemyCore.PluginLoader.Error{}` values carrying relevant plugin IDs and key. Use Kahn's algorithm with configured order as its stable tie-break. Build the complete ordered registration snapshot and per-plugin child-spec plan before returning success. Keep loader failure free of registry writes or child starts.

Focused S1–S5 and S8 loader assertions, plus duplicate-ID and malformed-manifest assertions, should pass at this layer; full-startup assertions remain red until Task 4. Check `mix compile --warnings-as-errors` for the contract and loader before integration.

### Task 4. Integrate validation and isolate plugin workers at startup
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 1, 2, 3
**Files:** apps/alchemy_core/lib/alchemy_core/plugin_supervisor.ex, apps/alchemy_core/lib/alchemy_core/plugin_worker_supervisor.ex, apps/alchemy_runtime/lib/alchemy_runtime.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8

Replace the unconditional non-empty-list raise in `PluginSupervisor.init/1` with a call to `PluginLoader.load(Application.get_env(:alchemy_runtime, :plugins, []))`. Always create the `:protected` named ETS table in that process, including for `[]`, using the supplied table-name start option or one production default. Validate and construct all entries before installing any; the owner inserts the complete snapshot synchronously before the plugin children start and before the next root child, the listener. On a validation error, startup aborts without registry writes or listener start. Preserve the existing production names, empty-list boot, and ten T29 root child IDs. Update `AlchemyRuntime.plugins/0`'s spec and docs from `[module()]` to `[atom()]` for OTP application atoms.

Put each plugin's workers under a per-plugin child supervisor, itself registered under `PluginSupervisor` with `restart: :temporary, type: :supervisor, shutdown: :infinity`. The inner supervisor uses `:one_for_one` with explicit `max_restarts` and `max_seconds`, permanent workers, and child IDs prefixed with the plugin ID. If a worker fails its first start, boot fails. If an already-started worker repeatedly crashes, its subtree exceeds restart intensity and terminates; the temporary parent child is not restarted, and core root and listener stay alive. Use the existing placeholder listener's process registration for S5/S7 until #3 creates a socket listener.

Run the S1–S8 test files, then the umbrella suite with `set -a; . ./.env.worktree; set +a; mix test` after `bin/setup`. Run `mix compile --warnings-as-errors` and `mix format`; review the diff. The passing S1–S8 suite must demonstrate deterministic registration, clean startup failure, all typed queries, worker crash isolation, and no discovery of unlisted code.
