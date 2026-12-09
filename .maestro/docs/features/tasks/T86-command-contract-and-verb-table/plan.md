# Plan: Command contract and verb table
**Status:** Approved
**Task:** T86 Command contract and verb table (#86)
**PRD:** GitHub issue #86@04ad5249ee9220b9c0e8cc68901d7aa6e9fd19e3

## Global constraints

Source of truth: [issue #86](https://github.com/fugufish/alchemy-mud/issues/86), [architecture proposal #19, sections 1 and 4](https://github.com/fugufish/alchemy-mud/issues/19#issuecomment-7559947110), and approved `qa-plan.md` at commit `1dc763c`. All S1–S7 scenarios are automated. There is no feature UX document and this is not user-facing; no seed data, accounts, flags, extra services, or sign-off setup are needed.

- Load order alone never selects a verb winner. No last-loaded-wins or numeric priorities. Conflict detection happens before any listener opens.
- Parsing, alias expansion, guard evaluation, and `run/2` dispatch are out of scope. Match only explicitly declared verb strings; `"l"` may match when listed, while `"lo"` does not acquire prefix semantics.
- Preserve the existing duplicate `{type, key}` failure before verb arbitration. The `:commands` registration key is exactly `{owner, name}`; overrides must not change or hide that identity.
- New command metadata is exactly `%{verbs: [String.t()], syntax: String.t() | nil, overrides: nil | {atom, atom}, variant: boolean}`. Task 3 reads optional fields with `Map.get` defaults for compatibility, but validates every `:commands` registration that has a `:verbs` key. Registrations without `:verbs` are legacy entries and contribute no verb rows.
- The plugin verb table is boot-time state. Runtime entity commands from #24 are outside this task. No schema migration or persistent storage is needed.
- `mix test` must pass. The first task writes failing ExUnit assertions for every automated scenario before implementation. All tests use existing fixture application and peer-startup helpers; listener tests read the assigned `MUD_PORT`, never a hard-coded port.

### Verified project facts

- `apps/alchemy_core/lib/alchemy_core/plugin_loader.ex` fetches only configured manifests, validates registrations, sorts plugins by `requires` with Kahn's algorithm, rejects duplicate `{type, key}`, and returns `%{ids, registrations, children}`. For unrelated ready plugins it preserves configured order; that order is not a conflict policy.
- `apps/alchemy_core/lib/alchemy_core/plugin_supervisor.ex` invokes the loader in `init/1`, creates the protected registry ETS table on success, and exits on loader error. `apps/alchemy_core/lib/alchemy_core/application.ex` places `AlchemyCore.TcpListener` after that supervisor.
- `apps/alchemy_core/lib/alchemy_core/plugin_registry.ex` provides typed registration lookup and `all/1`; `:commands` exists as a type, but no command verb table, command metadata validator, or `Alchemy.Command` module exists. Existing command fixture keys are atoms and have no verb metadata; the new validation skips these legacy entries.
- `AlchemyCore.Migrator.sources/1` calls `PluginLoader.load/1`. Verb conflict resolution must therefore remain outside that loader call so migration source discovery can work even with an unresolved verb conflict.
- `apps/alchemy_core/test/support/fixture_plugins.ex` builds synthetic manifests and registrations. `apps/alchemy_core/test/support/plugin_startup.ex` boots a real core application in an isolated peer and reports the listener PID. The four loader/registry test modules named in the QA plan already exercise these seams.

### Decisions and key assumption test

- **Pure resolution:** `AlchemyCore.CommandVerbTable.build(registrations, command_overrides)` returns `{:ok, table} | {:error, %AlchemyCore.PluginLoader.Error{}}`. Its `registrations` argument is an ordered list of `%{registration: %Alchemy.Plugin.Registration{}, requires: [plugin_id]}` descriptors: `requires` is the declaring manifest's **direct** dependency list. `PluginLoader.load/1` adds a direct-requirements map to its snapshot but does not resolve verbs; `PluginSupervisor.init/1` joins the snapshot's registrations to that map before calling `build/2`. Unit tests construct the same descriptors. This is the smallest addition needed to prove an override's dependency without global state or a second manifest read. `build/2` operates on data only; it creates no ETS table.
- **Lookup result:** `AlchemyCore.CommandVerbTable.lookup(table, verb)` is pure exact-match lookup on a built table. It returns one `%Registration{}` for an ordinary verb, an ordered list of `%Registration{}` only for variants, and `:error` for a miss. A small `PluginRegistry.fetch_verb/1` accessor reads the same result shape from production ETS. No prefix search.
- **Override rules:** a command-level winner must validly override **every** other claimant of its verb, with a direct `requires` edge to each target owner. An override target that is absent or does not claim that verb is a startup error. Runtime overrides settle any remaining conflict only when the `{owner, name}` target is a claimant. If a runtime entry names a different claimant from a valid command-level winner for the same verb, fail with `{:command_override_conflict, verb, details}`. Validate `command_overrides` as a map with binary verb keys and `{atom, atom}` values; missing config becomes `%{}`. Malformed or nonclaiming targets fail with structured errors.
- **Variants:** open decision 2 on #19 recommends `variant: true` in v1. S7 is isolated for withdrawal if the owner declines it. All claimants of a shared variant verb must set `variant: true`; mixed variant/non-variant claims conflict. A variant may not also declare `overrides`. Variants keep dependency order, including the loader's configured-order tie-break among unrelated plugins, as a sequence for later guard evaluation rather than an implicit winner.
- **Assumption test:** verify `Migrator.sources/1` still succeeds with a verb conflict that boot would reject (or that only runtime config would settle). This proves `PluginLoader.load/1` stays usable independently of runtime command overrides.

## Waves

1. **Wave 1:** Task 1 only. Add failing S1–S7 tests and fixture commands/manifests. Confirm they fail for the intended missing contract or behavior, without modifying production code.
2. **Wave 2:** Tasks 2 and 3 may run together. Their files are disjoint: Task 2 defines the author-facing command contract and docs; Task 3 builds and installs the verb table and owns structured errors. S1 goes green only after both tasks. Both depend on Task 1 and use the metadata shape above.
3. **Wave 3:** Task 4 runs integration cleanup and the full suite after both implementations. It owns no wave-2 files; production defects found here return to the owning task.

### Task 1. Write failing ExUnit coverage for S1–S7
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** `apps/alchemy_core/test/plugin_registries_test.exs`, `apps/alchemy_core/test/plugin_loader_validation_test.exs`, `apps/alchemy_core/test/plugin_loader_order_test.exs`, `apps/alchemy_core/test/plugin_loader_duplicate_key_test.exs`, `apps/alchemy_core/test/support/fixture_plugins.ex`, `apps/alchemy_core/test/support/plugin_startup.ex` (only if needed for runtime override injection or listener checks), `apps/alchemy_core/test/support/command_fixtures.ex` (only if fixture extraction helps), `apps/alchemy_core/test/migrator_verb_conflict_test.exs`
**Covers:** S1, S2, S3, S4, S5, S6, S7

Use direct registration fixtures for pure resolver and loader cases. Since `Alchemy.Command` does not yet exist, compile the macro fixture inside S1's test body so one missing module cannot prevent S2–S7 from running; use its result only in the local pure resolver test, not in a peer boot. S1 asserts macro-generated registration metadata, pure lookup of explicit `"l"`, and `"lo"` miss; an ordinary direct fixture checks registry fetch after boot. S2 follows `listener_startup_gate_test.exs`: read assigned `MUD_PORT`, prove it is free, boot conflicting fixture plugins through `TestPluginStartup.with_peer/4` with that port, assert `{:verb_conflict, "look", claimants}` and both keys, no listener PID, and `:econnrefused`. S3 reverses manifest order, proves an override without direct `requires` cannot win, checks a three-claimant case where a putative winner overrides only one other claimant, and checks an override target absent from that verb. S4 asserts a dependency-authorized override through the pure resolver. S5 asserts a runtime-selected claimant through the pure resolver; add invalid config shape, invalid target, and a conflicting runtime choice versus a valid command-level winner. S6 uses one plugin with two modules sharing one name and verifies the existing `{:duplicate_key, :commands}` failure through both `PluginLoader.load/1` and a peer boot, naming the repeated owner and `{owner, name}` key; add a wrong-owner command key and malformed `:verbs` metadata, each yielding structured `{:invalid_command, detail}`. S7 uses pure resolution for two `variant: true` claimants in dependency order, and separately checks mixed variant/non-variant conflict and `variant: true` plus `overrides` error. Keep S7 in a separate describe block so open decision 2 can withdraw it cleanly. Add a migrator regression test under S3 showing source resolution still works with conflicting command verbs. Keep claimant-list assertions insensitive to incidental list ordering except S7's deliberate order.

Run focused tests once to confirm red assertions, including a separate S7 failure. Do not make the tests pass by weakening expected outcomes.

### Task 2. Define `Alchemy.Command` registration contract
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** Task 1
**Files:** `apps/alchemy_core/lib/alchemy/command.ex`, `apps/alchemy_core/lib/alchemy/plugin/registration.ex`, `apps/alchemy_core/lib/alchemy/plugin.ex`
**Covers:** S1, S4, S6, S7

Implement `use Alchemy.Command, name:, verbs:` with optional `syntax:`, `overrides:`, and `variant:` declaration, plus `Alchemy.Command.registrations(owner, modules)` producing `%Alchemy.Plugin.Registration{type: :commands, key: {owner, name}, owner: owner, module: module, contract_version: Alchemy.Plugin.contract_version(), metadata: %{verbs: ..., syntax: ..., overrides: ..., variant: ...}}`. The proposal's `Move` example omits `syntax`, so default it to `nil`. Default `overrides` to `nil` and `variant` to `false`. Require explicit nonempty verb strings and a valid name; make missing or invalid declarations fail clearly. The module supplies declaration metadata, not parsing or execution; the plugin author supplies `run/2`. Document the metadata contract and Task 3's error reasons in the existing plugin and registration docs, replacing their blanket "no replacement policy" prose with the explicit verb-resolution policy while retaining duplicate-key rejection. Reuse the current manifest registration struct and contract version.

### Task 3. Resolve and install the startup verb table
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** Task 1
**Files:** `apps/alchemy_core/lib/alchemy_core/plugin_loader.ex`, `apps/alchemy_core/lib/alchemy_core/plugin_supervisor.ex`, `apps/alchemy_core/lib/alchemy_core/plugin_registry.ex`, `apps/alchemy_core/lib/alchemy_core/command_verb_table.ex`
**Covers:** S1, S2, S3, S4, S5, S6, S7

Keep `PluginLoader.load/1` free of verb resolution; only add command validation and a direct-requirements map to its ordered snapshot. Validate a command when its metadata contains `:verbs`: key exactly `{registration.owner, name}` with owner equal to manifest ID, name a non-nil atom, valid verb strings and optional metadata of the declared types. A wrong-owner key or malformed metadata returns `%Error{reason: {:invalid_command, detail}, plugins: [owner], key: key}`. Skip legacy command entries without `:verbs`; do not alter existing duplicate `{type, key}` ordering or `Migrator.sources/1` behavior.

Implement pure `AlchemyCore.CommandVerbTable.build(registrations, command_overrides)` and pure exact-match lookup with the result shape specified above. Use direct `requires` from the descriptors, never transitive reachability or incidental load order, to prove that a command-level winner overrides every other claimant. Report unresolved claims as `{:verb_conflict, verb, claimants}`; reject missing or nonclaiming override targets, malformed runtime config, and variant/override combinations with structured errors. A runtime override may settle a remaining conflict but must be a claimant; contradiction with a valid command-level override yields `{:command_override_conflict, verb, details}`. Task 3 owns all new `PluginLoader.Error` reasons and messages, including the verb and affected command keys.

In `PluginSupervisor.init/1`, after a successful load and **before any `:ets.new`**, read `Application.get_env(:alchemy_runtime, :command_overrides, %{})`, build the verb table, and abort on error. On success, install rows in the existing protected `PluginRegistry` ETS table as `{{:__verb__, verb_string}, registration_or_variant_list}` alongside the typed rows. `:__verb__` stays outside `Registration.types/0`; `PluginRegistry.all/2` must still return only typed registrations. Add small read accessors without restructuring registry functions. Keep the `PluginSupervisor.init/1` change minimal because parallel T105 adds `{:__active__, :ruleset}` rows and one startup call. A failed build leaves no partially visible table or listener. Do not introduce runtime mutation, numeric priority, or dispatch.

### Task 4. Reconcile integration and run the full suite
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** Task 2, Task 3
**Files:** `apps/alchemy_core/test/listener_startup_gate_test.exs`, `README.md` (only if a short command registration example is needed)
**Covers:** S1, S2, S3, S4, S5, S6, S7

Verify the normal application startup boundary still rejects verb conflicts before a TCP listener exists and that registry lookup and verb lookup agree after successful boot. Run focused S1–S7 tests, then `mix test` from the umbrella root. Fix failures in the owning implementation task, rerun only the affected checks, and finish with a passing full suite. Do not add seed data, accounts, or services for sign-off.
