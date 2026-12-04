# Plan: Plugin loader: everything is a plugin
**Status:** Draft
**Task:** T2 Plugin loader: everything is a plugin (#2)
**PRD:** GitHub issue #2@be1f282

## Global constraints

Source of truth: issue #2, the “Architecture proposal” comment on issue #28 (“Repository and startup” and “Plugin contract and interfaces”), and approved `qa-plan.md` @ `c1f3709`. S1–S8 are automated and not user-facing; no UX document or sign-off accounts are needed. Verified on this worktree: `AlchemyRuntime.plugins/0` reads the explicit `:alchemy_runtime, :plugins` list; `AlchemyCore.PluginSupervisor` currently raises for every non-empty list; `AlchemyCore.TcpListener` is a placeholder `GenServer` that opens no socket; and the core supervisor starts the plugin stage before the listener. These are project facts, not proposed behavior.

The implementation assumes the configured list contains OTP application atoms, and each application's environment names its `Alchemy.Plugin` manifest module. Fix and document one environment key (for example `:plugin_manifest`) and one manifest callback shape before implementation; tests must use that public contract. A plugin package declares `:alchemy_core` in `extra_applications`, but OTP start order does not discover, select, or register plugins. Do not scan modules or loaded applications. No hot loading: additions and removals require a release change. Keep game rules, protocol/event/tick/entity execution semantics, Phoenix integration, and migrations outside this task.

`Alchemy.Plugin` owns a real core contract-version constant and a versioned behaviour. Manifests declare ID, plugin version, required plugin IDs, core contract version, typed registrations, and optional supervised child specs. Every registration retains registry type, key, owner plugin ID, implementation module, and contract version. Supported types are protocol handlers, entity types, commands/aliases, rulesets, event handlers/subscriptions, and scheduled systems. Event subscription metadata may declare filters and execution mode, but dispatch belongs to #30. No registration order may silently resolve a duplicate: reject duplicate `(type, key)` unless a separately specified, explicit replacement policy is implemented; do not invent implicit last-wins behavior here. Reject duplicate plugin IDs and malformed manifest data as startup errors. Keep core free of compile-time dependencies on game plugins.

Resolve the configured manifests, validate *all* contracts and dependencies, topologically order them, and build registry state before the listener stage starts. A failed validation names the relevant plugin IDs and key/version where applicable and aborts startup. With an empty list, retain the existing infrastructure-only boot. A repeatedly crashing plugin worker must exhaust its own subtree's restart budget without bringing down `AlchemyCore.Supervisor` or `AlchemyCore.TcpListener`; choose a real supervision boundary and verify it rather than relying on `:one_for_one` alone. Registry lookup is read-only after boot; runtime mutation and hot reload are out of scope.

Task 1 alone writes failing tests for all S1–S8, test-only fixture modules under `apps/alchemy_core/test/support/`, and the `:test` `elixirc_paths` change in `apps/alchemy_core/mix.exs`. Run negative startup paths in an isolated BEAM or isolated, locally named supervisor instance so the already-booted test application is never stopped. Test the placeholder listener's registration/liveness for S5/S7; revisit socket assertions when #3 replaces it. Assert that reversing configured order does not change S1's dependency result, and explicitly load the unlisted fixture module in S8. Do not weaken these tests in later tasks.

From the umbrella root, run `bin/setup`, then `set -a; . ./.env.worktree; set +a; mix test`. Also run `mix compile --warnings-as-errors` and `mix format`. `.env.worktree` supplies the assigned `DB_PORT`; never hard-code a port. After Task 1 the new scenario tests must be red; later tasks run the focused files they make green; final validation runs the full suite. Preserve the T29 startup order and existing empty-plugin behavior. No code or test edits are part of this plan-writing task.

## Waves

Four sequential waves keep the red test contract, registry API, validation, and supervision integration independently reviewable. Each wave depends on the previous one; overlapping production files are therefore never edited by parallel tasks.

### Task 1. Write failing plugin scenarios and fixtures
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/mix.exs, apps/alchemy_core/test/support/fixture_plugins.ex, apps/alchemy_core/test/support/plugin_startup.ex, apps/alchemy_core/test/plugin_loader_order_test.exs, apps/alchemy_core/test/plugin_loader_missing_dependency_test.exs, apps/alchemy_core/test/plugin_loader_cycle_test.exs, apps/alchemy_core/test/plugin_loader_duplicate_key_test.exs, apps/alchemy_core/test/plugin_loader_contract_version_test.exs, apps/alchemy_core/test/plugin_registries_test.exs, apps/alchemy_core/test/plugin_supervisor_crash_test.exs, apps/alchemy_core/test/plugin_loader_unlisted_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8

Add `elixirc_paths` so `test/support` compiles only in `:test`. Create fixture manifests and workers for every scenario, including a worker that exceeds its own restart limit, and a compiled/loaded but unconfigured module. Give tests a helper that boots a fresh isolated startup instance with explicit plugin application environments and cleans up its processes/config. A separate BEAM process is acceptable for paths that intentionally fail application startup; it must report the failure and whether the listener ever registered. Keep tests deterministic and non-async wherever shared application environment or supervision names are touched.

Assert each QA scenario precisely: S1 checks A before B for `[B, A]` and the same result for `[A, B]`; S2/S3 name the missing ID or both cycle IDs; S4 names both owners and the conflicting key; S5 uses `Alchemy.Plugin`'s real version constant and proves the listener never registers; S6 looks up each typed registration and checks owner and module; S7 proves core and listener stay alive after the plugin subtree exhausts restarts; S8 proves the unlisted module is loaded yet absent from every registry. The suite is expected to fail on the current non-empty-list stub.

### Task 2. Define the plugin contract and typed registries
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy/plugin.ex, apps/alchemy_core/lib/alchemy_core/plugin_registration.ex, apps/alchemy_core/lib/alchemy_core/plugin_registry.ex, apps/alchemy_core/lib/alchemy_core/registries.ex
**Covers:** S6, S8

Define the behaviour callbacks, manifest/registration data shapes, and `Alchemy.Plugin.contract_version/0`. Specify the application-environment manifest key, identity/version format, required IDs, and optional child specs in module docs. Make registration values typed and inspectable; a lookup by `(type, key)` returns owner, implementation module, and contract version, while an absent key returns a stable not-found result. Registries must support constructing a complete validated snapshot for startup, not mutation by arbitrary plugins. Keep the existing `AlchemyCore.Registries` slot in the supervisor and its current unique Registry behavior needed by T29 tests. Do not give a registration type execution semantics or introduce a game-specific dependency.

S6/S8 lookup contracts now exist; their complete startup assertions remain red until loading is integrated. Document that replacement is unsupported in v1 so every duplicate is an error until a deliberate policy is designed.

### Task 3. Validate and order explicit manifests
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2
**Files:** apps/alchemy_core/lib/alchemy_core/plugin_loader.ex
**Covers:** S1, S2, S3, S4, S5, S8

Read only the configured application atoms from `:alchemy_runtime, :plugins`; read each manifest module from that application's environment, then call its behaviour callbacks. Reject missing or invalid manifests, duplicate IDs, unconfigured required IDs, dependency cycles, incompatible core contract versions, and duplicate `(registry type, key)` with useful errors. A stable topological sort places every required plugin before its dependent regardless of configured order; do not derive order from `extra_applications`, application startup, or module enumeration. Build a complete ordered registration snapshot and child-spec plan only after validation succeeds. Keep all failure paths free of partial registry writes or child starts. The loader's public return shape should make the ordered IDs, registrations, and child specs testable without changing production boot state.

Focused S1–S5 and S8 loader assertions should pass at this layer; full-startup assertions can remain red until Task 4. Check `mix compile --warnings-as-errors` for the contract and loader before integration.

### Task 4. Integrate validation and isolate plugin workers at startup
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 1, 2, 3
**Files:** apps/alchemy_core/lib/alchemy_core/plugin_supervisor.ex, apps/alchemy_core/lib/alchemy_core/plugin_registry.ex, apps/alchemy_core/lib/alchemy_core/registries.ex, apps/alchemy_core/lib/alchemy_core/plugin_worker_supervisor.ex, apps/alchemy_core/lib/alchemy_core/application.ex, apps/alchemy_core/lib/alchemy_core/tcp_listener.ex, apps/alchemy_runtime/lib/alchemy_runtime.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8

Replace the unconditional non-empty-list raise with synchronous loader validation and registry installation in the existing plugin stage. Start the listener only after the registry snapshot and plugin subtree are ready. Preserve the current empty-list boot and the T29 child ordering; alter startup wiring only where isolation or test-local names require it. Put each plugin's workers in its own bounded-restart subtree, registered under `PluginSupervisor` with a non-restarting (`:temporary`) child spec. When that subtree exhausts its restart intensity, the plugin stops but the parent does not repeatedly recreate it or propagate failure to the core root and listener. Ensure child-spec IDs cannot collide silently across plugins. Use the existing placeholder listener's process registration for S5/S7 until #3 creates a socket listener.

Run the S1–S8 test files, then the umbrella suite with `set -a; . ./.env.worktree; set +a; mix test` after `bin/setup`. Run `mix compile --warnings-as-errors` and `mix format`; review the diff. The passing S1–S8 suite must demonstrate deterministic registration, clean startup failure, all typed queries, worker crash isolation, and no discovery of unlisted code.
