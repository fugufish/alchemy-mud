# Plan: W1 — World plugin and hierarchy types
**Status:** Approved
**Task:** T97 W1 — World plugin and hierarchy types (#97)
**PRD:** #23 architecture proposal comment 7559988627, sections 1 and 7@2dc05ff
**User-visible:** no — this task adds plugin registrations, components and a programmatic spawn API; no player command or UI is exposed.

## Global constraints

**Sources and scope.** The owner brief fixes a new `apps/alchemy_world` umbrella app and the strict `world → area → zone → room` chain. The #23 architecture proposal comment 7559988627, sections 1 and 7, and the approved `qa-plan.md` at efb75d3 supply W1 scope and S1–S11. There is no separate brief, task PRD, UX document or architecture document in this feature folder. Task 1 alone must write compiling, failing tests for **all S1–S11** before behavior is implemented. The later tasks together must satisfy every scenario without weakening those tests. W2 exits, W3 location queries, W4 import/slug indexing, W5 boot/readiness, and W6–W8 placement, fan-out and recovery remain outside W1. No seed data, test accounts, flags, stubs, service setup or human sign-off is needed.

**Verified project facts.** `Alchemy.Plugin` contract version 2 already supports `:entity_types` and `:components`; `AlchemyFixturePlugin.Manifest` shows the registration shape, and `AlchemyCalendar.Manifest` shows an app-owned `plugin_manifest`. `Alchemy.Entity.Spawn.spawn/4` resolves registrations, casts default and supplied components before generating an id, then persists durable rows and attaches a branch. Its type metadata supports `container`, `components`, `persistence` and `restart`; its default restart is `{3, 5}`. `AlchemyCore.Entity.Store.load/3` returns a snapshot with `type`, `owner_plugin`, `parent_id` and cast components. The current `entities` table stores those three hierarchy fields, and `EntitySupervisor.children/1` exposes attached children. `PluginRegistry.fetch/3` supports an explicit test ETS registry. `config/config.exs` enables only `:alchemy_telnet` by default; `config/test.exs` replaces that list with `[]`; `config/runtime.exs` accepts an `ALCHEMY_PLUGINS` override outside tests. Calendar and charset follow the optional release `:load` pattern. Exact-list tests in core and telnet pin the default plugin list. `release_applications_test.exs` checks named release app modes and the exact default runtime plugin list, but does **not** assert the complete release application set. The approved QA plan uses SQL Sandbox and `AlchemyCore.EntityHelpers` for durable entity tests.

**Owner decisions and implementation assumptions.** Use manifest id `:world` and type keys `{:world, :world | :area | :zone | :room}` (the OTP app remains `:alchemy_world`), following the fixture's separation of app and manifest id. Register all four as `container: true`, `persistence: :durable`. Give world, area and zone the ordinary `{3, 5}` restart budget; choose a documented, higher room budget of `{10, 5}` so room failure bursts are less likely to evict occupants. This is a static per-type budget, not occupancy-aware logic. Register durable `:slug` and `:description` on all four, and durable `:region_meta` only on area and zone. The plugin spawn input is `spawn(type_atom, parent_id_or_nil, %{slug: %{value: binary}, description: %{name: binary, long_text: binary}, region_meta: %{scope: binary | nil, tags: map}}, opts)`; `:region_meta` is supplied only for area/zone, and optional components may be omitted. Component `cast/1` accepts atom or string keys. `:slug` casts to `%{value: nonblank_valid_utf8_string}` and rejects a missing, blank, non-string or non-storable value; it round-trips unchanged. Direct core Spawn also rejects an omitted slug because it casts registered defaults from `%{}`. `:description` casts to `%{name: string, long_text: string}` with empty strings for omitted fields. `:region_meta` casts to `%{scope: string | nil, tags: map}` with `nil` and `%{}` defaults; recursively normalize nested `tags` map keys to strings before saving, so JSON reload yields the same component state and unrelated consumers can read `scope` by the registered key. All values must be JSON-storable. Slug uniqueness and lookup belong to W4. These payload shapes and restart numbers are architectural choices, not verified upstream facts; pin them in Task 1's S4/S10 tests.

**Hierarchy and failure boundary.** Expose `AlchemyWorld.spawn(type, parent, components, opts \\ [])`, accepting only the four world type atoms and the component map above. Require `parent == nil` for world, and a persisted `{:world, expected_type}` parent for each other type. Read the parent's `owner_plugin` and `type` from the existing `entities` row before calling `Alchemy.Entity.Spawn.spawn/4`; never infer type solely from a live process or from `container: true`. Use the `repo:` option, defaulting to `Alchemy.Repo`, for that precheck and the core spawn. Return a structured `{:error, {:invalid_parent, expected_type, actual_or_missing}}` for missing, wrong, foreign or non-root parents; map a non-UUID parent id to `{:invalid_parent, expected_type, :missing}` without querying. Return a structured slug error for missing/invalid slug. A failed precheck must leave entity/component row counts and branch/Contents membership unchanged. Propagate core spawn/storage/attach errors without translating a partially completed write into success. Parent validation and core spawn are separate operations, so a concurrent parent removal can still be rejected by core's existing transactional parent check; no new lock or core schema change is justified for W1. Direct generic core Spawn already rejects missing slug through component casting, but can bypass the plugin's parent-type rule; document that boundary rather than pretending the core registration enforces hierarchy.

**Coordination and files.** T49 owns core Branch, Contents, entity-store schema and `parent_id` handling. Do not edit any `apps/alchemy_core` file. Use only `apps/alchemy_world` and the root `mix.exs` release list. Leave both `config/config.exs` and `config/test.exs` unchanged, avoiding T105/T85's config work and preserving exact default-list tests. Enable the optional plugin through `ALCHEMY_PLUGINS` when needed; do not make it a default. No migration is needed for W1 because core stores parent IDs and component JSON already. If T49 changes the parent-row read contract, coordinate its stable `entities(owner_plugin, type, parent_id)` read shape before implementing Task 3; do not silently add a core patch. No per-app `.formatter.exs` is needed. Rejected: core-owned world types, because they would put game hierarchy rules in the generic entity layer. Rejected: a new plugin schema or slug index, because W4 owns importer identity and uniqueness. Rejected: validating after spawn, because S5–S9 require zero writes and attachments on rejection.

## Waves

| Wave | Tasks | Gate |
| --- | --- | --- |
| 1 | 1 only | All S1–S11 tests compile and fail for missing world behavior; app scaffold compiles. |
| 2 | 2 | Manifest, entity modules and components satisfy S1, S2 and S11. |
| 3 | 3 | Plugin spawn API satisfies S3–S10 and keeps rejection atomic. |
| 4 | 4 | Release ships the optional world app; default plugin config stays unchanged; S1–S11 pass together. |
| 5 | 5 | Full umbrella verification and diff review complete. |

### Task 1. Scaffold the app and write all failing QA scenarios
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_world/mix.exs, apps/alchemy_world/test/test_helper.exs, apps/alchemy_world/test/manifest_test.exs, apps/alchemy_world/test/hierarchy_spawn_test.exs, apps/alchemy_world/test/hierarchy_rejection_test.exs, apps/alchemy_world/test/region_meta_test.exs, apps/alchemy_world/test/support/world_helpers.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11

Create only the minimal umbrella Mix app and test support needed for compilation. Its `mix.exs` declares `{:alchemy_core, in_umbrella: true}` and `{:alchemy_fixture_plugin, in_umbrella: true, only: :test, runtime: false}`, `elixirc_paths(:test) == ["lib", "test/support"]`, and `env: [plugin_manifest: AlchemyWorld.Manifest]`. Use `Alchemy.TestSupport.setup_database!([])` in `test_helper.exs`: it runs only core migrations, so the absent world manifest cannot crash test setup in wave 1. No plugin migration is needed later. Write the approved manifest, hierarchy, rejection and region metadata assertions with runtime module lookup or `apply/3` where missing modules would otherwise prevent compilation. Test S1/S2 metadata and registered component keys, and S11 both fixture-plugin load orders with independent registry snapshots. Test S3/S4 persisted `parent_id`, live Contents membership and the pinned map payloads; S5 missing/invalid slug with unchanged row, component and branch counts plus reload stability; S6–S9 every illegal parent case, including a non-UUID parent id returning `:missing`, with the same unchanged-state evidence; S10 generic registered `:region_meta` readback after nested key normalization. Use SQL Sandbox shared ownership, existing entity helpers and on-exit detach for every spawned id. Record the expected focused failures. Do not implement manifest, components or spawn behavior in this wave.

### Task 2. Register durable hierarchy types and components
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_world/lib/alchemy_world/manifest.ex, apps/alchemy_world/lib/alchemy_world/entity.ex, apps/alchemy_world/lib/alchemy_world/component/slug.ex, apps/alchemy_world/lib/alchemy_world/component/description.ex, apps/alchemy_world/lib/alchemy_world/component/region_meta.ex
**Covers:** S1, S2, S4, S5, S10, S11

Implement the manifest with four distinct durable container registrations and the three component registrations. Use one simple `Alchemy.Entity` callback module for all four types unless their behavior diverges; its `init/1` keeps the supplied attach data and performs no database read before spawn commits. Each component implements `Alchemy.Component`'s key/version/persistence/cast/upgrade callbacks, accepts atom- and string-key input and returns a stable atom-key map. Slug casting rejects missing, blank, non-string and non-storable values. Description and region metadata have valid empty defaults; keep region metadata generic and round-trippable. Assert room restart metadata is more tolerant than the other three types. Confirm manifest loading with the sibling fixture plugin in both orders. Do not register `:exits` or start plugin children.

### Task 3. Implement the plugin's strict spawn boundary
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 2
**Files:** apps/alchemy_world/lib/alchemy_world.ex, apps/alchemy_world/lib/alchemy_world/hierarchy.ex
**Covers:** S3, S4, S5, S6, S7, S8, S9, S10

Expose the pinned plugin API and validate the requested type, required slug and exact parent type before calling core Spawn. For non-root types, query the persisted parent through the selected `repo:` (default `Alchemy.Repo`) using the existing `entities` columns; distinguish absent, malformed, foreign-owner and wrong-depth parents in the structured error. Validate UUID shape before SQL so malformed IDs return `:missing`. Pass `registry:` and `repo:` through to core for testability; use the selected repo for the precheck. Let core cast, insert, save and attach the accepted entity; do not duplicate its transaction or create a branch directly. Keep world root-only. Read back a detached/reloaded slug and generic region metadata in the Task 1 tests. Confirm no row, component row or process appears after any precheck error, then run S3–S10.

### Task 4. Compose the optional world plugin in production
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 3
**Files:** mix.exs, apps/alchemy_world/README.md
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11

Add `alchemy_world: :load` to the `alchemy` release, following calendar and charset. Do not change the default plugin list. The existing `release_applications_test.exs` checks individual `:load` modes and the default `[:alchemy_telnet]` runtime list, not an exact release app set, so no core test edit is required. Document enabling via `ALCHEMY_PLUGINS` (include `alchemy_telnet` explicitly when retaining telnet), the plugin spawn API, strict hierarchy, component payloads, restart budget, error shapes and W1 scope boundary. Run focused S1–S11 tests after release composition, including both load orders.

### Task 5. Verify the integrated W1 contract
**Role:** qa
**Tier:** pool
**Wave:** 5
**Depends on:** 4
**Files:** none — verification only
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11

Run the focused world-plugin tests, full umbrella `mix test`, `mix compile --warnings-as-errors` and `mix format --check-formatted` with the worktree's assigned environment. Inspect `git diff` and obtain a reviewer-role diff review. Check that S5–S9 reject before any insert/attach, the room budget and all four container flags remain registered, the test plugin override stays isolated, and no `apps/alchemy_core`, `config/config.exs` or `config/test.exs` file changed. Report failures for correction without altering tests to hide them.
