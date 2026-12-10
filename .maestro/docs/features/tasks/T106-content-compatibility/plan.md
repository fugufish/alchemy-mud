# Plan: Content compatibility
**Status:** Approved
**Task:** T106 Content compatibility (#106)
**PRD:** GitHub issue #106@047a8f64d62b8bf1b80c49f5379e42aaf6ea616b

## Global constraints

Source: approved `qa-plan.md` at `e1f0770`, restating issue #106 AC1–AC6 and scenarios S1–S7. `gh issue view 106` could not reach GitHub. No separate brief, PRD file, or UX document exists here. This is backend only: no database seeds, accounts, external services, or interactive setup. Run `mix test` and dispatch QA before PR.

**Verified facts.** T105 supplies `Alchemy.Ruleset` with versioned action/effect descriptors, pure `resolve/3`, `AlchemyCore.Ruleset`, and boot-time selection. `PluginSupervisor.init/1` installs a protected ETS registration table, selects a ruleset, then installs handlers. `PluginRegistry.active(:ruleset)` reads the selection. `PluginLoader` rejects unconfigured manifest `requires` targets; `requires` does not install plugins. `AlchemyRuntime` reads `:game_features_enabled` and `:ruleset`. No content registry or `apps/alchemy_open_legend` exists in this checkout.

**Assumptions to test.** Use an explicit in-memory `:alchemy_runtime, :content` list as boot input; absent means `[]`. A neutral record has stable `:id`, `:kind`, `:content_version`, and capabilities with tags, targets, and versioned action/effect descriptors. `:ruleset_refs` is an opaque map: any non-empty value requires explicit `:ruleset_id`. Core must not name or branch on ruleset-specific reference keys. Validate the entire batch against the selected registration before publishing. Read active content through a core accessor, not raw config. These interfaces are proposed, not existing facts.

**Invariants.** Neither neutral records nor intents name an `AlchemyOpenLegend` module. Content compatibility cannot select or install a ruleset. After successful selection exactly one `:rulesets` registration exists. A declared `:ruleset_id` that differs from its module's `id/0` returns `:ruleset_mismatch` for both S3 and S7, including when the declared ID names no loaded ruleset. Check every versioned action/effect against advertised kinds and content version against `content_version/0`. Unknown action/effect IDs and version mismatches have distinct reasons. A failed batch publishes no content, including an earlier valid record. Empty content preserves disabled no-game boot; disabled features with supplied content fail `:no_active_ruleset`. No DB migration is needed for an in-memory catalog; persistence, reload, and replay need later design.

**Error contract.** Define `AlchemyCore.ContentCompatibility.Error` with `message/1` and reasons `:missing_compatibility`, `:ruleset_mismatch` (S3 and S7), `:unknown_action`, `:unknown_effect`, `:content_version_mismatch`, `:no_active_ruleset`, and `:invalid_record`. Every message names the content ID and configured active key, including when no registration is active. A `:ruleset_mismatch` message also names the declared `:ruleset_id`. Carry expected/actual details where useful. A validator error writes nothing; boot exits with it before handlers and workers.

**T107 boundary.** T107 owns the Open Legend `mix.exs`, plugin module, `Ruleset`, `Components.*`, `Creation`, and `AttributeDice`. T106 adds only `AlchemyOpenLegend.Kinds` and `AlchemyOpenLegend.Content.*` in that app. If T107 has not landed, Task 1 creates only minimal `mix.exs` and `test/test_helper.exs`; no plugin module or Ruleset stub. Whoever merges second rebases. T107 currently advertises empty action/effect kinds, so S1 uses a complete test fixture ruleset. T107 must later wire these descriptors into its own Ruleset.

**Rejected alternatives.** Core does not encode ruleset-specific reference names or formulas, infer activity from `requires`, select from content, or add persistent storage. Content selection violates T105's boot selection; storage introduces migration/replay work absent from the criteria. Leave `PluginLoader` unchanged and change `RulesetSelection` only if S5 proves it wrong.

## Waves

Task 1 alone in Wave 1 creates the minimal app host if absent, then writes failing tests for all S1–S7, plus registry isolation and neutrality. The controller resolved the checker conflict by moving the host and S1 test into Task 1; this supersedes the review's proposed S1 split while preserving test-first behavior. Later waves are sequential because the adapter uses the core schema and boot wiring uses both. All S1–S7 startup cases boot isolated `:peer` nodes following `ruleset_startup_test.exs` / `ruleset_facade_test.exs`: `async: false`, `:game_features_enabled` true except the explicit disabled case, source-string fixture modules/manifests, and full `Alchemy.Ruleset` callback sets using the T105 startup stub as template. Stop peers and restore environment after each case.

### Task 1. Establish the app host and write failing tests for S1–S7
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_open_legend/mix.exs, apps/alchemy_open_legend/test/test_helper.exs, apps/alchemy_open_legend/test/content_adapter_test.exs, apps/alchemy_core/test/content_compatibility_test.exs, apps/alchemy_core/test/ruleset_selection_requires_test.exs, apps/alchemy_core/test/ruleset_neutrality_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7

If T107 landed, use its app unchanged. Otherwise create only sibling-style umbrella `mix.exs` with `build_path`, `config_path`, `deps_path`, `lockfile`, app `:alchemy_open_legend`, and `{:alchemy_core, in_umbrella: true}`; no `:plugin_manifest`. Add `ExUnit.start()` test helper. The QA plan's no-op Ruleset stub is intentionally dropped because it touches T107 ownership and S1 uses a complete test fixture. Then write the app-local S1 test: its own `async: false` peer helper cannot use `alchemy_core/test/support`, adds `-pa` for both app ebins, and compiles fixture modules/manifests from source strings. Pin `AlchemyOpenLegend.Kinds` descriptors and adapter arguments: neutral capability plus active registration or its `id/0`, `version/0`, `content_version/0` values. The adapter never calls `AlchemyOpenLegend.Ruleset`. Boot the fixture as active, then call `AlchemyCore.Ruleset.resolve(intent, snapshot, roll_context)` with no registration argument. Assert spell, item, NPC content and intents contain no Open Legend module name. `mix test apps/alchemy_open_legend` must load S1 and fail on the missing adapter.

Use QA plan core test names. Fixture rulesets have distinct keys and `id/0` values (`:open_legend` and another), full callbacks, and source-string manifests. Fixture content covers a non-empty opaque `:ruleset_refs` with/without declaration, unknown action/effect IDs, wrong content version, a different active ruleset, and an ID naming no loaded ruleset. S3 and S7 both assert `:ruleset_mismatch`; S7 uses a declared ID naming no loaded ruleset. Their messages name the content ID, declared ID, and configured active key. Include disabled features plus supplied content, expecting `:no_active_ruleset`. Assert the remaining reasons and messages name content ID and configured key. Boot tests prove selection precedes validation and failure precedes handlers; do not claim to inspect the dead supervisor table. Pure-validator and publisher tests use a test-owned ETS table and valid-then-invalid batch to assert `{:error, _}` and zero rows. A successful batch tests ContentRegistry lookup and asserts `PluginRegistry.all/1,2` and `fetch/2,3` never return content, including when called with the internal tag. Add the three new core files to `@required` in `ruleset_neutrality_test.exs` and assert they remain game-neutral.

For S5 configure **both** A and B in `:plugins`, A requiring B. (a) Both register `:rulesets`, B's key equals configured key: expect `:duplicate_rulesets` naming both, nothing active. (b) B exports all callbacks but has no `:rulesets` registration, configured key equals B's ID, A also has no registration: expect `:missing_ruleset`. (c) B is sole `:rulesets` registration: expect B selected. Exercise real loader/selection. No production edits.

**Done:** All S1–S7 tests exist and fail only for missing content/adapter implementation; the optional host loads S1, and S5 verifies existing selection or exposes a specific defect.

### Task 2. Define neutral schema, validation, and publication
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy/content.ex, apps/alchemy_core/lib/alchemy_core/content_compatibility.ex, apps/alchemy_core/lib/alchemy_core/content_registry.ex
**Covers:** S2, S3, S4, S6, S7 (pure checks)

Define neutral records/capabilities; treat `:ruleset_refs` as opaque and reject any non-empty value without `:ruleset_id`. Implement the exact Error contract above. Pure batch validator takes `(records, active_registration, configured_key)` and returns all accepted records or one error, without writes or `resolve/3`. Compare the declaration with the selected module's `id/0` and return `:ruleset_mismatch` for every nonmatching ID, whether or not another module with that ID is loaded. Check `content_version/0`, `action_kinds/0`, and `effect_kinds/0`. Non-empty input with no active registration returns `:no_active_ruleset`.

Define one fixed internal tag in `ContentRegistry` (such as `:__content__`) shared by its accessor and the publisher called by PluginSupervisor. Publisher takes only validated records, builds all rows, and calls **one** `:ets.insert(table, rows)`; the validator never publishes. Add explicit-table accessor for test-owned ETS and return no active content when table is absent.

**Done:** Pure validator, atomic publisher, and ContentRegistry tests pass; PluginRegistry leak checks and boot scenarios remain red until Task 4.

### Task 3. Implement Open Legend descriptors and adapter
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2
**Files:** apps/alchemy_open_legend/lib/alchemy_open_legend/kinds.ex, apps/alchemy_open_legend/lib/alchemy_open_legend/content.ex, apps/alchemy_open_legend/lib/alchemy_open_legend/content/adapter.ex
**Covers:** S1

Implement `AlchemyOpenLegend.Kinds` and `AlchemyOpenLegend.Content.*` against Task 1's failing S1 test. Produce T105 intents from neutral capabilities and active identity, preserving tags/target data. Return actionable errors for unsupported shapes. Never call `AlchemyOpenLegend.Ruleset`; keep calculations and components in T107.

**Done:** S1 passes with the active fixture; no T107-owned source file is edited.

### Task 4. Wire boot validation and hide content from plugin lookup
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 1, 2, 3
**Files:** apps/alchemy_core/lib/alchemy_core/plugin_supervisor.ex, apps/alchemy_core/lib/alchemy_core/plugin_registry.ex, apps/alchemy_runtime/lib/alchemy_runtime.ex
**Covers:** S2, S3, S4, S6, S7

Immediately after `RulesetSelection.select/2`, read `:alchemy_runtime, :content` once, validate the whole batch against the selected registration, then publish with one `:ets.insert(table, rows)` before `install_event_handlers/1`. Error exits before handlers/workers. Make Task 1's disabled-features-plus-content case pass with `:no_active_ruleset`. Use ContentRegistry's fixed tag. Guard `PluginRegistry.all/1,2` and `fetch/2,3` against it, as `:__verb__` is guarded. Update PluginSupervisor and PluginRegistry moduledocs for validation and internal rows. Add `AlchemyRuntime.content/0` with `[]` default while core reads the same application key directly.

**Done:** S2–S4, S6, S7 and existing ruleset startup tests pass; only validated content appears through ContentRegistry, never plugin lookup.

### Task 5. Verify S5 and integration
**Role:** dev
**Tier:** pool
**Wave:** 5
**Depends on:** 1, 2, 3, 4
**Files:** apps/alchemy_core/lib/alchemy_core/ruleset_selection.ex (only if S5 proves incorrect), apps/alchemy_core/test/ruleset_selection_requires_test.exs (only plugin-list/requires-graph fixture repair)
**Covers:** S1, S2, S3, S4, S5, S6, S7

Run focused scenarios, retaining S5's three expected outcomes. Repair only malformed configured plugin lists or `requires` graphs in that fixture; do not weaken assertions. Leave PluginLoader unchanged and RulesetSelection unchanged if S5 passes. Otherwise make the smallest selection fix preserving T105 duplicate/mismatch rules. Run full `mix test`, dispatch QA on the cheapest cloud tier to run it once before PR, and review diff for T107 ownership and core neutrality.

**Done:** S5's three cases and full `mix test` pass, QA has run the suite, and no unapproved T107 source edits remain.

## Risks

- Content will likely come from plugin registrations later. Keep the validator interface `(records, active_registration, configured_key)` stable; adapt only the input source.
- Selection identity alone does not prove validity; check advertised kind descriptors and content version independently.
- Validation must finish before handlers/workers; publisher inserts the whole accepted batch once. A dead supervisor table cannot prove absence on boot failure, so the test-owned table test does.
- The second merger rebases the host files. T107 must adopt T106 descriptors in its Ruleset for real Open Legend resolution.
