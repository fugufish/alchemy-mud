# Plan: Content compatibility
**Status:** Draft
**Task:** T106 Content compatibility (#106)
**PRD:** GitHub issue #106@047a8f64d62b8bf1b80c49f5379e42aaf6ea616b

## Global constraints

Source of truth: approved `qa-plan.md` at `e1f0770`, which restates issue #106's AC1–AC6 and defines automated scenarios S1–S7. `gh issue view 106` could not reach GitHub in this worktree. No separate brief, PRD file, or UX document exists here. This is backend only; no seed data, accounts, flags beyond runtime application config, external services, or sign-off setup are needed. Run the full `mix test` suite and dispatch QA before the PR, following repository workflow.

**Verified project facts.** T105 provides `Alchemy.Ruleset` with versioned action/effect descriptors, pure `resolve/3`, `AlchemyCore.Ruleset` validation, and boot-time `AlchemyCore.RulesetSelection`. `PluginSupervisor.init/1` loads a manifest snapshot, installs registrations in its protected ETS table, selects the active ruleset, then installs handlers. `PluginRegistry.active(:ruleset)` reads the selected registration. Manifest `requires` is a dependency list; selection inspects `:rulesets` registrations. `AlchemyRuntime` reads `:game_features_enabled` and `:ruleset`. There is no content registry or `apps/alchemy_open_legend` in this checkout.

**Architectural assumptions to prove in Task 1.** Use an explicit, in-memory `:alchemy_runtime, :content` list of neutral content maps as the boot input; an absent list is empty. A content record has a stable `:id`, `:kind` (`:spell`, `:item`, or `:npc`), `:content_version`, and zero or more neutral capabilities, each with tags, targets, and versioned action/effect descriptors. Ruleset-specific attribute, boon, bane, and feat references live in a separate `:ruleset_refs` field and require an explicit compatibility declaration `:ruleset_id`. Validate the entire list against the already selected active registration before publishing any active content. Read active content through a core-owned accessor, not through raw application config. These are new interfaces, not existing project facts; Task 1's fixture tests should pin their shape before implementation.

**Invariants and boundaries.** Content records and produced intents contain identifiers and data, never an `AlchemyOpenLegend` module. A compatibility declaration does not choose or install a ruleset; only T105's selected registration determines activity. A ruleset-specific record must declare `:ruleset_id`, and it must equal the selected module's `id/0`; if it names an unloaded ruleset, the same validation fails. Every versioned action/effect must appear in the active ruleset's advertised kinds; a content-version mismatch has a distinct reason from an unknown kind. A failed batch exposes no active content, even if earlier records were valid. Disabled game features with no selected ruleset may boot only with empty content; supplied content fails closed. Core owns schema and validation; Open Legend owns descriptors and translation. No DB schema or migration is needed for this in-memory catalog. Persisted content, reload, migration, and replay semantics require later design before they are introduced.

**T107 boundary.** T107 owns `apps/alchemy_open_legend/mix.exs`, the plugin module, `AlchemyOpenLegend.Ruleset`, `Components.*`, `Creation`, and `AttributeDice`. T106 may add only `AlchemyOpenLegend.Kinds` and `AlchemyOpenLegend.Content.*` in that app. If T107 has not landed, create only a minimal `mix.exs` and an empty plugin module to host T106; do not add a temporary Ruleset or edit any other T107 file. Whoever merges second rebases. T107's current Ruleset plan advertises empty action/effect kinds, so S1 uses a test fixture ruleset that advertises T106's descriptors. Wiring those descriptors into the real T107 Ruleset is a sibling integration step, not an edit for T106.

**Rejected alternatives.** Do not put Open Legend IDs or formulas in core, infer compatibility from manifest `requires`, select a ruleset from content, or add a DB-backed content store for this task. A content-backed ruleset selector would violate T105's immutable boot selection; a persistent store adds migration and replay questions absent from the acceptance criteria. Do not change `RulesetSelection` for AC5 unless its regression test proves current selection incorrect.

## Waves

Wave 1 contains Task 1 alone: write failing tests for every automated QA scenario, including all fixtures. Later waves keep dependent work sequential. Tasks share a wave only when their file sets are independent and disjoint. Run focused tests as implementation lands, then `mix test` once after integration.

### Task 1. Write failing tests and isolated fixtures for S1–S7
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_open_legend/test/content_adapter_test.exs, apps/alchemy_core/test/content_compatibility_test.exs, apps/alchemy_core/test/ruleset_selection_requires_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7

Use the QA plan's exact test files and scenario assertions. Define two minimal test-only `Alchemy.Ruleset` implementations, one registered under `:open_legend` and one under a different key, with distinct `id/0` values. Define neutral spell, item, and NPC content; declared and undeclared `:ruleset_refs`; unknown action/effect IDs; a wrong content version; and a `requires`-only fixture plugin. S1 builds intents through `AlchemyOpenLegend.Content` and calls `AlchemyCore.Ruleset.resolve/3` with the fixture registration; assert no Open Legend module occurs in either input records or output intents. S2–S4, S6, and S7 exercise actual supervisor boot after selection, assert actionable errors name content ID and active key where required, and assert rejected records never appear through the active-content accessor. Include a valid record before an invalid one to prove batch atomicity. S5 verifies that a plugin present only via `requires` and not itself the sole `:rulesets` registration cannot become active, even when its key matches config; retain T105 duplicate/mismatch behavior. Use isolated peer nodes or distinct registry tables/processes, restore runtime env per case, and keep fixtures independent of T107 components. Tests should fail for missing implementation, not malformed setup. No production edits in this task; the adapter test file can be staged before the optional stub app exists.

### Task 2. Establish the Open Legend app host only if absent
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_open_legend/mix.exs, apps/alchemy_open_legend/lib/alchemy_open_legend/plugin.ex
**Covers:** S1 (test host)

If T107 has landed, make no changes. Otherwise add a minimal umbrella app (`:alchemy_open_legend`, prefix `AlchemyOpenLegend`) with `:alchemy_core` dependency and an empty plugin module; do not register it, implement a Ruleset, or add T107-owned game modules. This task enables compilation of T106's app-local test while avoiding ownership of sibling code.

### Task 3. Define the neutral content schema and compatibility validator
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2
**Files:** apps/alchemy_core/lib/alchemy/content.ex, apps/alchemy_core/lib/alchemy_core/content_compatibility.ex, apps/alchemy_core/lib/alchemy_core/content_registry.ex
**Covers:** S2, S3, S4, S6, S7

Define/document a neutral record and capability contract with stable IDs, tags, targets, versioned action/effect descriptors, `:content_version`, optional `:ruleset_id`, and explicit `:ruleset_refs` for attributes, boons, banes, and feats. Keep module names out of serialized records. Implement a pure batch validator taking content plus the selected registration and configured active key; return either all accepted records or a structured error containing record ID, reason, and relevant active key/expected/actual values. Reject malformed records, missing declarations for specific references, mismatched or unknown `:ruleset_id`, unknown action/effect `{id, version}`, and content-version mismatches. Compare against the selected ruleset module's `id/0`, `content_version/0`, `action_kinds/0`, and `effect_kinds/0`; do not scan loaded applications for eligibility. Make `ContentRegistry` a read-only accessor over active entries in the existing protected ETS table, returning none while the table is absent. The validator must not publish partial results or call `resolve/3`.

### Task 4. Add Open Legend descriptors and the content adapter
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 1, 2, 3
**Files:** apps/alchemy_open_legend/lib/alchemy_open_legend/kinds.ex, apps/alchemy_open_legend/lib/alchemy_open_legend/content.ex, apps/alchemy_open_legend/lib/alchemy_open_legend/content/adapter.ex
**Covers:** S1

Add versioned action/effect descriptors in `AlchemyOpenLegend.Kinds` and translate a validated neutral capability to the intent shape required by `Alchemy.Ruleset`/`AlchemyCore.Ruleset.resolve/3`: descriptor IDs/versions, ruleset ID/version, content version, actor, target, and effects. Preserve tags and target information as data without exposing an Open Legend module name in the record or intent. Return an actionable adapter error for unsupported capability shapes. Keep rules calculations and character components in T107. The S1 fixture ruleset should advertise the descriptors that this module emits.

### Task 5. Wire atomic validation into runtime boot
**Role:** dev
**Tier:** pool
**Wave:** 5
**Depends on:** 1, 3, 4
**Files:** apps/alchemy_core/lib/alchemy_core/plugin_supervisor.ex, apps/alchemy_runtime/lib/alchemy_runtime.ex
**Covers:** S2, S3, S4, S6, S7

Add one content-validation step immediately after `RulesetSelection.select/2` succeeds and before event-handler installation or worker startup. Read `:alchemy_runtime, :content` once. Validate the complete list first, then insert accepted records under a separate internal ETS key namespace so `PluginRegistry.all/1` still exposes only registrations. On error, exit startup with the structured compatibility error; the supervisor's table disappears and no rejected content is active. Empty content leaves no active entries and preserves current disabled/no-game boot. If the plugin supervisor restarts, selection and content validation rerun from config before reactivation. Document `AlchemyRuntime.content/0` and keep its default in sync with the core read without introducing a core-to-runtime dependency.

### Task 6. Verify selection regression and integration
**Role:** dev
**Tier:** pool
**Wave:** 6
**Depends on:** 1, 3, 4, 5
**Files:** apps/alchemy_core/lib/alchemy_core/ruleset_selection.ex (only if S5 proves incorrect), apps/alchemy_core/test/ruleset_selection_requires_test.exs (only fixture/assertion repairs)
**Covers:** S1, S2, S3, S4, S5, S6, S7

Run the focused scenario tests, including real boot ordering and explicit active-content absence on every failure. AC5 is a selection check: leave `RulesetSelection` unchanged if its current registration-only behavior passes; if the test exposes a defect, make the smallest selection fix and retain its duplicate/mismatch rules. Then run full `mix test` and hand the same suite to QA on the cheapest cloud tier before PR. Review the final diff for T107 file ownership and content neutrality. No DB seed, test account, service, or interactive setup is needed.

## Risks

- The static runtime content list is an assumption; if a content loader is added concurrently, keep the same validator and boot ordering while adapting only the source boundary. Prove this against S2–S7 before publication.
- A rule-set ID alone cannot prove a record is valid: the selected module's advertised versions and kinds must be checked independently, with distinct errors for unknown IDs and version mismatches.
- Boot failures must occur before event handlers and workers run. Publishing records one at a time would leak a valid prefix on a later failure; validate the whole batch before one publication step.
- The missing T107 app requires a temporary minimal host. The second merger must rebase and resolve the host files against T107 without expanding T106 ownership.
- T107's initial Ruleset returns empty action/effect lists. This task proves the adapter against a fixture; real Open Legend resolution remains dependent on T107 adopting these descriptors in its own Ruleset.
