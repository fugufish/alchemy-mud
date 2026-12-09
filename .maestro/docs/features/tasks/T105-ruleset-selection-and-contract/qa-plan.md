# QA Plan: Ruleset selection and contract
**Status:** Approved
**Task:** T105 Ruleset selection and contract (#105)
**PRD:** GitHub issue #105@04ad5249ee9220b9c0e8cc68901d7aa6e9fd19e3

## Scenarios

| Id | Scenario | Source | Mode | User-facing | Test |
|---|---|---|---|---|---|
| S1 | With game features enabled and no loaded ruleset registration, boot fails before play begins and the actionable error identifies the missing ruleset. | AC1 | automated | n | `apps/alchemy_runtime/test/ruleset_startup_test.exs` — `fails boot with actionable missing ruleset error when game features are enabled` |
| S2 | With game features disabled and no loaded ruleset registration, runtime boot succeeds without requiring or selecting a ruleset. | AC1 | automated | n | `apps/alchemy_runtime/test/ruleset_startup_test.exs` — `boots without a ruleset when game features are disabled` |
| S3 | With two loaded ruleset registrations, boot fails and the error identifies both registrations so the duplicate can be corrected. | AC2 | automated | n | `apps/alchemy_runtime/test/ruleset_startup_test.exs` — `fails boot naming both duplicate ruleset registrations` |
| S4 | With exactly one `:open_legend` registration and runtime key set to `:open_legend`, or omitted to use its default, boot resolves that registration once; repeated facade calls use the same active ruleset for the process lifetime. | AC3 | automated | n | `apps/alchemy_core/test/ruleset_facade_test.exs` and `apps/alchemy_runtime/test/ruleset_startup_test.exs` — `selects configured or default open_legend registration once and retains it for process life` |
| S5 | Given a rules-owned character record missing its ruleset id, and separately one missing its ruleset version, facade validation rejects each and names the missing field. | AC4 | automated | n | `apps/alchemy_core/test/ruleset_facade_test.exs` — `requires ruleset id and version on rules-owned character records` |
| S6 | A stub ruleset resolves an intent against a snapshot and roll context; the facade result carries a typed outcome, component change requests, and events, while stored snapshot component values remain unchanged until an entity handler applies requests. | AC5 | automated | n | `apps/alchemy_core/test/ruleset_facade_test.exs` — `returns typed resolution without applying component change requests` |
| S7 | An unknown versioned action identifier, mismatched ruleset version, and mismatched content version each return an actionable error with no component change requests. | AC6 | automated | n | `apps/alchemy_core/test/ruleset_facade_test.exs` — `rejects unknown action and ruleset or content version mismatches without changes` |
| S8 | Inspect the core modules implementing `Alchemy.Ruleset` and the facade; none contains Open Legend attribute, defense, boon, bane, or feat formulas. | AC7 | automated | n | `apps/alchemy_core/test/ruleset_neutrality_test.exs` — `core ruleset contract and facade contain no Open Legend formulas` (static source scan of the relevant core modules) |

## Risk areas

- Startup selection must happen after plugin registrations are installed but before play begins. A test that calls a selector directly without exercising runtime startup can miss incorrect supervision order or an accidental late selection.
- Verify the zero-ruleset case both with game features enabled (must fail) and disabled (must boot). A default key must not silently turn a missing registration into a boot success.
- Duplicate errors should report both registration identities even when registration order varies. Avoid assertions that depend on an unspecified registry enumeration order.
- The facade's active ruleset must be stable for its whole process lifetime. Repeated access after another registry mutation attempt, or after unrelated config access, must not re-resolve to a different module.
- Test each rules-owned character omission independently so validation can name the precise missing field. Malformed or unowned records should not obscure the required id/version contract.
- Resolution purity requires checking the original snapshot after a successful resolution and before any entity handler runs. Merely asserting that change requests are returned does not prove the facade avoided applying them.
- Unknown action identifiers and ruleset/content version mismatches are separate compatibility failure paths; each must be actionable and must return zero change requests.
- The Open Legend neutrality scan must target core contract/facade implementation sources rather than the entire repository, where Open Legend names may legitimately appear in configuration, tests, docs, or plugin code.

This task has no UI or user-facing behavior. All scenarios are backend startup or in-process contract checks; sign-off readiness is not applicable.

### Seed data and fixtures

No database seed is required. Startup tests should use isolated plugin manifests/registrations for zero, one, and duplicate ruleset cases. Facade tests should use a stub ruleset registration, an immutable snapshot with known component values, and fixed intent/roll-context fixtures. The static neutrality test reads only core behavior and facade source files.

### Accounts

None. All scenarios run as backend ExUnit tests.

### Flags and config

No external feature flag service is required. Tests must set the runtime game-features enablement explicitly for both enabled and disabled boot cases. Exercise `alchemy_runtime`'s `:open_legend` ruleset key both explicitly and with the default omitted.

### Services

Use the repository's normal `mix test` environment and required local test dependencies. No web, mud, or external service is used, so no dynamic service ports are needed.

### Stubs and reset

Use per-test stub manifests and uniquely named registry tables/processes so registrations cannot leak between cases. Stop isolated runtime/facade processes and restore application environment after each test. Resolution fixtures must remain immutable; only an explicit entity-handler test helper may apply returned requests.

### Setup command

`true` (no interactive setup; ExUnit fixtures and service lifecycle are managed by the test suite).
