# QA Plan: Content compatibility
**Status:** Draft
**Task:** T106 Content compatibility (#106)
**PRD:** GitHub issue #106@047a8f64d62b8bf1b80c49f5379e42aaf6ea616b

## Scenarios

| Id | Scenario | Source | Mode | User-facing | Test |
|---|---|---|---|---|---|
| S1 | A spell, item, or NPC described with neutral tags, targets, and versioned effect ids is translated by the Open Legend adapter into an intent `AlchemyCore.Ruleset.resolve/3` accepts, and the resulting content record and intent name no Open Legend module. | AC1 | automated | n | `apps/alchemy_open_legend/test/content_adapter_test.exs` — `translates neutral spell, item, and NPC capabilities into an intent resolve accepts without naming a module` |
| S2 | Content that cites an Open Legend attribute, boon, bane, or feat id and declares `:open_legend` compatibility is accepted by startup validation when the active ruleset is `:open_legend`. | AC2 | automated | n | `apps/alchemy_core/test/content_compatibility_test.exs` — `accepts open_legend-declared content when open_legend is the active ruleset` |
| S3 | The same Open Legend-declared content is rejected by startup validation when the active ruleset is a different registered ruleset, and the error names both the content id and the active ruleset key. | AC3 | automated | n | `apps/alchemy_core/test/content_compatibility_test.exs` — `rejects open_legend-declared content under a different active ruleset and names the content id and active key` |
| S4 | Content that cites ruleset-specific attribute, boon, bane, or feat ids but declares no ruleset compatibility fails startup validation, and the error names the content. | AC4 | automated | n | `apps/alchemy_core/test/content_compatibility_test.exs` — `rejects content citing ruleset-specific ids with no compatibility declaration` |
| S5 | A plugin installed only because another plugin's manifest `requires` it is not selected as the active ruleset even though its registration key matches the configured key, unless it is itself the single `:rulesets` registration. | AC5 | automated | n | `apps/alchemy_core/test/ruleset_selection_requires_test.exs` — `does not select a requires-only installed plugin as the active ruleset` |
| S6 | Validating content that names an unknown action or effect identifier, or whose content version does not match the active ruleset's `content_version/0`, returns an actionable error and the content is not marked active. | AC6 | automated | n | `apps/alchemy_core/test/content_compatibility_test.exs` — `rejects unknown action or effect ids and content version mismatches without marking content active` |
| S7 | Validating content whose declared `:ruleset_id` does not match any loaded ruleset's `id/0` returns an actionable error naming the content id and the configured active ruleset key, mirroring S3 for a ruleset that was never selected rather than merely different. | AC3, AC6 | automated | n | `apps/alchemy_core/test/content_compatibility_test.exs` — `rejects content whose ruleset_id names no loaded ruleset` |

## Risk areas

- Boot ordering: content validation must run after `AlchemyCore.RulesetSelection.select/2` has stored the active ruleset, so validation always sees the real active key rather than a stale or absent one. A test that calls the content validator directly without exercising supervisor startup order can hide a race where content is checked before selection completes.
- Error messages for AC3, AC4, and AC6 must each name the specific content id and, where relevant, the active ruleset key, not just a generic `:incompatible` atom — assert on message content, not just the error shape, the way `AlchemyCore.RulesetSelection.Error` does for selection failures.
- `requires` on a plugin manifest proves installation, not ruleset activity (AC5). The regression this guards against is treating any loaded `:rulesets`-shaped module as eligible once its owning plugin is present via `requires`; test with a `requires`-pulled plugin whose key happens to equal the configured key but which is not the sole `:rulesets` registration, and confirm selection still follows `AlchemyCore.RulesetSelection`'s existing duplicate/mismatch rules rather than a new requires-based shortcut.
- Version mismatches (AC6) must be distinguished from unknown-identifier failures in the error reason so callers can tell "this id doesn't exist" from "this id exists at a version the active ruleset no longer serves"; do not collapse both into one generic reason.
- Content must never be marked active on any AC3/AC4/AC6 failure path. Assert the negative explicitly (e.g. by checking it is absent from wherever "active content" is tracked) rather than only asserting the error was returned, since a bug could return an error while still marking the content active as a side effect.
- Fixture rulesets: scenarios need a fixture `:open_legend` ruleset registration and a second, differently-keyed fixture ruleset so AC2/AC3 can switch the active ruleset between runs without depending on T107's real `alchemy_open_legend` application. Keep both fixtures minimal `Alchemy.Ruleset` implementations distinct from any adapter under test.
- The Open Legend adapter (AC1) is being built concurrently with sibling task T107's `alchemy_open_legend` app. Per the agreed split, T106 owns only `AlchemyOpenLegend.Kinds` and `AlchemyOpenLegend.Content.*` in that app; if T107 has not landed when this task starts, a minimal stub `alchemy_open_legend` app (mix.exs, app module, a no-op `AlchemyOpenLegend.Ruleset`) is needed to host them, and S1's test must not assume any other part of T107's eventual implementation (Components, Creation, AttributeDice).
- Neutral capability descriptions (tags, targets, effect ids) must round-trip through the adapter without ever surfacing an Open Legend module name in the content record or the produced intent — a regression here would silently reintroduce ruleset coupling into content, defeating the point of AC1.

This task has no UI or user-facing behavior. All scenarios are backend startup-validation and adapter-translation checks; sign-off readiness is not applicable.

### Seed data and fixtures

No database seed is required. Tests need: a fixture `:open_legend` ruleset registration (minimal `Alchemy.Ruleset` implementation) and a second, differently-keyed fixture ruleset registration, both usable interchangeably as the "active ruleset" across cases; fixture neutral content records (spell, item, NPC) with tags/targets/effect ids, some declaring `:open_legend` compatibility citing Open Legend-specific ids and some omitting the declaration; a fixture plugin manifest pulled in only via another plugin's `requires` to exercise AC5.

### Accounts

None. All scenarios run as backend ExUnit tests.

### Flags and config

No external feature flag service is required. Tests must set `:alchemy_runtime`'s `:game_features_enabled` and `:ruleset` application env to select which fixture ruleset (if any) is active for each case, following the same pattern as T105's startup tests.

### Services

Use the repository's normal `mix test` environment and required local test dependencies. No web, mud, or external service is used, so no dynamic service ports are needed.

### Stubs and reset

Use per-test stub manifests and uniquely named registry tables/processes so registrations cannot leak between cases, consistent with T105. Restore application environment (`:game_features_enabled`, `:ruleset`) after each test. The Open Legend adapter fixtures must not depend on the real `alchemy_open_legend` app beyond the stub described above, so S1 keeps passing regardless of T107's landing order.

### Setup command

`true` (no interactive setup; ExUnit fixtures and service lifecycle are managed by the test suite).
