# Plan: Ruleset selection and contract
**Status:** Draft
**Task:** T105 Ruleset selection and contract (#105)
**PRD:** GitHub issue #105@04ad5249ee9220b9c0e8cc68901d7aa6e9fd19e3

## Global constraints

Source of truth: issue #105 (text supplied by the controller after GitHub access failed), the cited #18 architecture proposal, and approved `qa-plan.md` at `96640d8` (S1–S8). There is no feature UX document. All scenarios are automated and backend only. No seed data, accounts, setup scripts, external flags, or sign-off services are needed; QA setup is `true`. Tests use isolated peer nodes, manifests, and application environment, with cleanup after each case.

**Verified project facts.** `Alchemy.Plugin.Registration` already admits `:rulesets`; `AlchemyCore.PluginLoader` validates configured manifests and rejects duplicate `{type, key}` registrations; `AlchemyCore.PluginRegistry` reads the protected ETS table owned by `AlchemyCore.PluginSupervisor`. `AlchemyCore.Application` starts that supervisor before `AlchemyCore.TcpListener`. `AlchemyRuntime` currently exposes only the plugin list; `config/test.exs` empties it. No game-feature enablement or Open Legend app exists yet. `Alchemy.Entity.Components` provides the validating writes, and `AlchemyCore.Entity.Server` delegates events to entity callbacks. `AlchemyCore.Entity.Store` persists component snapshots. These are the #21 boundaries; do not change its supervision tree or component store.

**Architectural assumptions to prove in Task 1.** Add explicit `:alchemy_runtime, :game_features_enabled` (default `false` while no game plugin ships) and `:alchemy_runtime, :ruleset` (default `:open_legend`). A future playable composition sets the former to `true` and includes its ruleset plugin. The selected registration can be stored as an internal entry in the existing plugin ETS table, keyed separately from `:rulesets`, without adding a registry or a supervisor child. The plugin supervisor validates and chooses it after loading the manifest snapshot and before the listener starts. An absent table or disabled game features means the facade reports no active ruleset. Test peer boots must show that this preserves existing no-game startup.

**Contract invariants.** Core contains no Open Legend formulas or Open Legend-specific component fields. `resolve(intent, snapshot, roll_context)` is pure: it neither writes components nor dispatches events. Its success value is typed and contains an outcome, component change requests, and events; the entity handler remains the sole applier of changes. Errors are actionable and name offending registration, field, action/effect ID, or version; errors return no change requests. Action and effect identifiers are named and versioned; module names are not content identifiers. Every rules-owned character carries ruleset ID and ruleset version. Selection is immutable for the lifetime of the plugin supervisor's table; runtime config changes do not reselect. Changing a deployed ruleset or persisted character shape later requires a release and migration plan; T105 adds no migration because it adds no stored shape or rules component. Audit insertion, replay, fixed-seed traces, component upgrades, game formulas, creation UI, command parsing, and presentation belong to later work.

**Interfaces and sequencing.** Add `Alchemy.Ruleset` as the neutral behaviour with identity/version, creation-step definitions, character validation, initial component data, derivation, supported versioned action/effect identifiers, and pure resolution callbacks. Add `AlchemyCore.Ruleset` as the facade exposing `creation_steps`, `validate_character`, `derive`, and `resolve/3`; it reads the selected registration, not the plugin list, on each call. Use typed `Alchemy.Ruleset.Resolution` and `Alchemy.Ruleset.Error` values. The startup selector checks the count before key matching: zero is allowed only with game features disabled, two distinct keys fail with both owner/key identities, and exactly one enabled registration must match the configured key and callback contract. The existing loader still owns duplicate *same-key* errors. Rejected: a new registry, per-character selection, per-call re-resolution of `:rulesets`, a new supervision child, and applying component requests in the facade.

## Waves

Wave 1 consists solely of Task 1, which writes failing tests for all eight approved scenarios. Wave 2 implements the neutral contract and facade. Wave 3 integrates selection into plugin startup and runtime configuration. Tasks within a wave are not concurrent unless their file sets are disjoint; each wave below contains one task. Run `mix test` after implementation and leave Task 1's assertions intact.

### Task 1. Write failing tests for every approved scenario
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_runtime/test/ruleset_startup_test.exs, apps/alchemy_core/test/ruleset_facade_test.exs, apps/alchemy_core/test/ruleset_neutrality_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8

Use exactly the QA-plan test files; all three paths fit the current umbrella layout. In `ruleset_startup_test.exs`, boot real `:alchemy_core` in isolated `:peer` nodes with fixture manifests and explicit `:game_features_enabled` values. Check missing, disabled, duplicate, explicit/default `:open_legend`, listener absence on failed boot, and stable active selection after config changes. In `ruleset_facade_test.exs`, use a stub behaviour implementation and immutable snapshot; check both missing character fields separately, typed success without component mutation, and each unknown action, ruleset-version, and content-version error with zero requests. In `ruleset_neutrality_test.exs`, scan only the new core contract and facade source paths for forbidden Open Legend formula content. Define test-only manifests/modules in these test files or existing support without adding a production plugin. Keep failure messages attributable to missing implementation, rather than broken fixtures. No code changes in this task.

### Task 2. Define the neutral ruleset behaviour and facade
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy/ruleset.ex, apps/alchemy_core/lib/alchemy/ruleset/resolution.ex, apps/alchemy_core/lib/alchemy/ruleset/error.ex, apps/alchemy_core/lib/alchemy_core/ruleset.ex
**Covers:** S4, S5, S6, S7, S8

Specify callback data and return shapes in `Alchemy.Ruleset`: `id/0`, `version/0`, `content_version/0`, `creation_steps/0`, `validate_character/1`, `initial_components/1`, `derive/1`, `action_kinds/0`, `effect_kinds/0`, and `resolve/3`. Use named IDs plus positive schema versions in action/effect descriptors and intents; reject unknown action IDs and ruleset/content version mismatches before calling a resolver. Validate `ruleset_id` and `ruleset_version` on rules-owned character records, naming either missing field. The facade forwards through the boot-selected registration and normalizes success/error types; it does not call `Components.put/update/delete`, `Store.save`, or the event bus. A disabled or unavailable ruleset returns a typed unavailable error. Keep core descriptions generic so S8 is meaningful. The selected registration is read from the existing `PluginRegistry` table's internal active key; do not enumerate registrations in each facade call.

### Task 3. Select and validate one ruleset during startup
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2
**Files:** apps/alchemy_core/lib/alchemy_core/plugin_supervisor.ex, apps/alchemy_core/lib/alchemy_core/plugin_loader.ex, apps/alchemy_core/lib/alchemy_core/plugin_registry.ex, apps/alchemy_runtime/lib/alchemy_runtime.ex, config/config.exs, config/test.exs
**Covers:** S1, S2, S3, S4, S7

Read `:alchemy_runtime, :game_features_enabled` and `:alchemy_runtime, :ruleset` once during plugin-supervisor initialization. Default the key to `:open_legend`; leave game features disabled in current base/test composition. Validate the `:rulesets` slice of the loader snapshot before any playable listener starts. Reject more than one registration regardless of game enablement, naming both; when enabled, also reject zero registrations, a sole key that differs from the configured key, or missing behaviour callbacks. When disabled, install no active selection and permit zero or one registered ruleset. Preserve the loader's existing duplicate-key validation. Install the chosen registration under an internal non-`:rulesets` key in the existing protected ETS table at the same startup stage as the manifest registrations; this table's owner lifetime is the selection lifetime. Document the internal entry and accessor in `PluginRegistry`, and keep `all(:rulesets)` limited to manifest registrations. Do not add a registry or alter #21's children or storage. Run the startup and facade scenario files, then the full `mix test` suite.

## Risks

- A future game composition could set `:game_features_enabled` without including its ruleset plugin. S1 makes that a deliberate startup failure naming the configured key.
- Existing fixture plugins register `:rulesets` without implementing this new behaviour. With game features disabled, they must remain loadable for current registry tests; strict callback checks apply only to the selected active registration.
- Two registrations with different keys are legal to the generic loader but invalid for playable ruleset selection. S3 must exercise that separate failure and name both identities regardless of enumeration order.
- The active entry is lost if the plugin supervisor and its table restart. The existing core supervisor uses `:one_for_one`, so the listener may remain alive during that restart. Facade calls must fail closed while the table is absent, and reinitialization must revalidate selection before restoring it. T105 does not change the supervisor topology. A ruleset change after boot requires a controlled restart and migration plan.
- The QA plan says “content version” but current core has no content registry or content schema. T105 only checks the version supplied in the intent/snapshot against the active ruleset's declared content version; later content storage work must define migration and replay semantics.
