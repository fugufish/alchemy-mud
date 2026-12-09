# Plan: Command contract and verb table
**Status:** Draft
**Task:** T86 Command contract and verb table (#86)
**PRD:** GitHub issue #86@04ad5249ee9220b9c0e8cc68901d7aa6e9fd19e3

## Global constraints

Source of truth: [issue #86](https://github.com/fugufish/alchemy-mud/issues/86), [architecture proposal #19, sections 1 and 4](https://github.com/fugufish/alchemy-mud/issues/19#issuecomment-7559947110), and approved `qa-plan.md` at commit `1dc763c`. All S1–S7 scenarios are automated. There is no feature UX document and this is not user-facing; no seed data, accounts, flags, extra services, or sign-off setup are needed.

- Load order alone never selects a verb winner. No last-loaded-wins or numeric priorities. Conflict detection happens before any listener opens.
- Parsing, alias expansion, guard evaluation, and `run/2` dispatch are out of scope. Match only explicitly declared verb strings; `"l"` may match when listed, while `"lo"` does not acquire prefix semantics.
- Preserve the existing duplicate `{type, key}` failure before verb arbitration. The `:commands` registration key is exactly `{owner, name}`; overrides must not change or hide that identity.
- The plugin verb table is boot-time state. Runtime entity commands from #24 are outside this task. No schema migration or persistent storage is needed.
- `mix test` must pass. The first task writes failing ExUnit assertions for every automated scenario before implementation. All tests use existing fixture application and peer-startup helpers; listener tests read the assigned `MUD_PORT`, never a hard-coded port.

### Verified project facts

- `apps/alchemy_core/lib/alchemy_core/plugin_loader.ex` fetches only configured manifests, validates registrations, sorts plugins by `requires` with Kahn's algorithm, rejects duplicate `{type, key}`, and returns `%{ids, registrations, children}`. For unrelated ready plugins it preserves configured order; that order is not a conflict policy.
- `apps/alchemy_core/lib/alchemy_core/plugin_supervisor.ex` invokes the loader in `init/1`, creates the protected registry ETS table on success, and exits on loader error. `apps/alchemy_core/lib/alchemy_core/application.ex` places `AlchemyCore.TcpListener` after that supervisor.
- `apps/alchemy_core/lib/alchemy_core/plugin_registry.ex` provides typed registration lookup and `all/1`; `:commands` exists as a type, but no command verb table, command metadata validator, or `Alchemy.Command` module exists. Existing command fixture keys are atoms and have no verb metadata, so the loader must ignore those legacy entries when building the verb table unless those fixtures are deliberately migrated.
- `apps/alchemy_core/test/support/fixture_plugins.ex` builds synthetic manifests and registrations. `apps/alchemy_core/test/support/plugin_startup.ex` boots a real core application in an isolated peer and reports the listener PID. The four loader/registry test modules named in the QA plan already exercise these seams.

### Architectural assumptions to verify

- **A1 — configuration:** `:alchemy_runtime, :command_overrides` is a map from an exact verb string to an existing `{owner, name}` claimant. The loader accepts that map as an explicit option; `PluginSupervisor` passes the runtime value. Invalid targets fail startup with a structured loader error. This avoids mutable global config in pure loader tests.
- **A2 — override precedence:** A valid command-level `overrides` settles its claimed shared verb. Runtime overrides settle conflicts still unresolved after that step. A runtime entry for a verb with a single claimant should be validated but need not change it. The issue does not specify precedence when both override mechanisms name different winners; tests should expose that case before implementation if it matters.
- **A3 — variants:** open decision 2 on #19 recommends `variant: true` in v1. S7 is implemented as an isolated test and resolver branch. If the owner declines variants, remove that branch and withdraw S7/AC6; shared verbs then follow the ordinary conflict rule. Variants retain dependency order (including the loader's configured-order tie-break for unrelated plugins), but this ordering is only a sequence for later guard evaluation, never an implicit single winner.
- **A4 — public result:** expose a read-only `AlchemyCore.CommandVerbTable.lookup/1` (and a table-name overload for tests) returning a registration or ordered registration list; absence returns `:error`. Confirm the exact result shape in Task 1 before implementation. Keep the underlying ETS table owned by `PluginSupervisor`, not by a new long-running process.

## Waves

1. **Wave 1:** Task 1 only. Add failing S1–S7 tests and fixture commands/manifests. Confirm they fail for the intended missing contract or behavior, without modifying production code.
2. **Wave 2:** Tasks 2 and 3 may run together. Their files are disjoint: Task 2 defines the author-facing command contract; Task 3 builds and installs the verb table. Both depend on Task 1 and coordinate on the `{owner, name}` registration and metadata shape fixed by its assertions.
3. **Wave 3:** Task 4 runs integration cleanup and the full suite after both implementations. It owns only documentation and test-support adjustments not touched in wave 2; production defects found here return to the owning task.

### Task 1. Write failing ExUnit coverage for S1–S7
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** `apps/alchemy_core/test/plugin_registries_test.exs`, `apps/alchemy_core/test/plugin_loader_validation_test.exs`, `apps/alchemy_core/test/plugin_loader_order_test.exs`, `apps/alchemy_core/test/plugin_loader_duplicate_key_test.exs`, `apps/alchemy_core/test/support/fixture_plugins.ex`, `apps/alchemy_core/test/support/plugin_startup.ex` (only if needed for runtime override injection or listener checks)
**Covers:** S1, S2, S3, S4, S5, S6, S7

Use command fixtures with `run/2`, exact declared verbs, and distinct `{owner, name}` keys. Since `Alchemy.Command` does not yet exist, compile the macro fixture inside S1's test body or otherwise defer its compilation so one missing module cannot prevent S2–S7 from running; use direct registration fixtures for the loader cases. S1 asserts macro-generated registration metadata, registry fetch, explicit `"l"` match, and `"lo"` miss. S2 boots through `TestPluginStartup.with_peer/4`, asserts `{:verb_conflict, "look", claimants}` within the structured startup error, both identities, no listener PID, and no bound listener at the assigned port. S3 reverses manifest order and separately proves that `overrides` without `requires` is unresolved. S4 proves a dependency-authorized command override selects B. S5 proves a valid runtime `command_overrides` target selects its claimant and an invalid target fails visibly. S6 asserts the existing `{:duplicate_key, :commands}` error and `{owner, name}` key before any verb override can apply. S7 tests two `variant: true` claimants in dependency order in a separate describe block so open decision 2 can withdraw it cleanly. Keep claimant-list assertions insensitive to incidental list ordering except S7's deliberate order.

Run focused tests once to confirm red assertions, including a separate S7 failure. Do not make the tests pass by weakening expected outcomes.

### Task 2. Define `Alchemy.Command` registration contract
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** Task 1
**Files:** `apps/alchemy_core/lib/alchemy/command.ex`, `apps/alchemy_core/lib/alchemy/plugin/registration.ex`, `apps/alchemy_core/lib/alchemy/plugin.ex`
**Covers:** S1, S4, S6, S7

Implement `use Alchemy.Command, name:, verbs:` with optional `syntax:`, `overrides:`, and `variant:` declaration, plus `Alchemy.Command.registrations(owner, modules)` producing `%Alchemy.Plugin.Registration{type: :commands, key: {owner, name}, owner: owner, module: module, contract_version: Alchemy.Plugin.contract_version(), metadata: %{verbs: ..., syntax: ..., overrides: ..., variant: ...}}`. The proposal's `Move` example omits `syntax`, so give it a documented default. Require explicit nonempty verb strings and a valid name; make missing or invalid declarations fail clearly. The module supplies declaration metadata, not parsing or execution; the plugin author supplies `run/2`. Document the metadata contract in the existing plugin and registration docs. Reuse the current manifest registration struct and contract version.

### Task 3. Resolve and install the startup verb table
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** Task 1
**Files:** `apps/alchemy_core/lib/alchemy_core/plugin_loader.ex`, `apps/alchemy_core/lib/alchemy_core/plugin_supervisor.ex`, `apps/alchemy_core/lib/alchemy_core/plugin_registry.ex`, `apps/alchemy_core/lib/alchemy_core/command_verb_table.ex`
**Covers:** S1, S2, S3, S4, S5, S6, S7

Extend the loader snapshot with a validated verb map after existing duplicate-key rejection and before installation. Derive claimants from ordered manifests. For a shared verb, accept a command override only when the overriding command names the other command's exact key and its declaring manifest directly `requires` the overridden owner; otherwise report a structured `{:verb_conflict, verb, claimants}`. Apply runtime `command_overrides` to unresolved conflicts only, verifying that its target is one of that verb's claimants. Preserve multiple entries only when all shared claimants opt into `variant: true`; their order follows dependency-ordered manifests. A command's override declaration never replaces the typed registration. Install the complete verb map into the supervisor-owned ETS table at boot and add exact-match read APIs; a failed build must leave no partially visible table or listener. Keep `PluginRegistry.fetch(:commands, key)` behavior intact. Make diagnostic messages identify the verb and command keys. Do not introduce runtime mutation, numeric priority, or dispatch.

### Task 4. Reconcile integration and run the full suite
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** Task 2, Task 3
**Files:** `apps/alchemy_core/test/listener_startup_gate_test.exs`, `apps/alchemy_core/test/support/command_fixtures.ex` (if extracted from Task 1), `README.md` (only if a short command registration example is needed)
**Covers:** S1, S2, S3, S4, S5, S6, S7

Verify the normal application startup boundary still rejects verb conflicts before a TCP listener exists and that registry lookup and verb lookup agree after successful boot. Keep any helper extraction file-disjoint from Task 1's test files. Run focused S1–S7 tests, then `mix test` from the umbrella root. Fix failures in the owning implementation task, rerun only the affected checks, and finish with a passing full suite. Do not add seed data, accounts, or services for sign-off.
