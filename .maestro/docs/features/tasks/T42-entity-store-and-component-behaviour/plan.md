# Plan: Entity store and component behaviour
**Status:** Draft
**Task:** T42 Entity store and component behaviour (#42)
**PRD:** GitHub issue #42@e83c82d

## Global constraints

Source of truth: the acceptance criteria and scope of issue #42, sections 2 and 3 of the architecture proposal on #21 (comment 7491425785), and the approved `qa-plan.md` @ `3995121` (S1–S10). All ten scenarios are automated and not user-facing. No UX document, seed data, throwaway accounts, or sign-off sheet. Scope is the `entities` and `entity_components` tables, app-generated UUIDv7 ids, the `Alchemy.Component` behaviour, the in-process `Alchemy.Entity.Components` write API, and a store that loads through each component's upgrade chain and saves durable snapshots. Out of scope: calling the store from entity `init/1`, background or shutdown flush, rehydration (F4), plugin registration of components and entity types (F3), and component-change events, an event log, or replay (#22).

These facts were checked on this worktree. `Alchemy.Repo` uses `otp_app: :alchemy_core`. Core migrations are the no-op `20261204000000_core_baseline.exs` and `20261205000000_create_notifier_queue.exs`. `apps/alchemy_core/test/test_helper.exs` calls `Alchemy.TestSupport.setup_database!([])`, pauses the notifier, then `ExUnit.start()`. That helper migrates pending core migrations and leaves the SQL sandbox in `:manual` mode. `:test` compiles `test/support`. Runtime deps are `ecto_sql`, `postgrex`, `telemetry`, and `thousand_island`. There is no UUID package. Elixir on this machine is 1.20.5: `JSON.encode!/1` writes atom keys as JSON strings and raises `Protocol.UndefinedError` for a tuple. `repo_config_test.exs` fails the build if `Ecto.Migrator.run/3` is called with a literal path. `AlchemyCore.MigrationCase` already owns the scratch database `alchemy_test_migrator`.

T43 (container supervision) owns `apps/alchemy_core/lib/alchemy_core/entity/branch.ex`, `apps/alchemy_core/lib/alchemy_core/entity/server.ex`, `apps/alchemy_core/lib/alchemy_core/entity_supervisor.ex`, and a new `Entity.Contents`. Do not create or edit those files. Do not edit `apps/alchemy_core/lib/alchemy/entity.ex`: its callbacks and moduledoc stay as they are. This plan needs nothing from that behaviour. Do not add a supervision child, and do not change `application.ex`, `test_helper.exs`, `mix.exs`, or runtime config.

**UUIDv7 is hand-rolled in `Alchemy.Entity.Id`.** D5: the application generates the id. There is no database round trip and the `id` column has no default, including no `gen_random_uuid()`. `generate/0` is monotonic for the life of the node, including two calls in the same millisecond, so the later canonical string sorts after the earlier one. `generate/1` takes a zero-arity clock that returns the unix millisecond. `generate/0` passes `&System.system_time(:millisecond)`. Layout is RFC 9562: 48-bit timestamp, version nibble `7`, 12-bit `rand_a`, variant bits `10`, 62-bit `rand_b`. State is an `:atomics` ref in `:persistent_term` (spin lock, last timestamp, `rand_a`, `rand_b`), created once under `:global.trans/2`. No process holds it. A clock that has moved forward reseeds `rand_a` and `rand_b` from `:crypto.strong_rand_bytes/1`. Otherwise `rand_b` increments, carries into `rand_a`, and on overflow the stored timestamp bumps by 1 ms and the random bits reseed. Format the 16 bytes with `Ecto.UUID.load!/1`.

**jsonb keys stay strings until `cast/1`.** `load` passes the decoded map into `upgrade/2` and then `cast/1`. It never calls `String.to_atom/1`. `upgrade/2` receives and returns string-key maps, one stored version per call. `cast/1` accepts string keys or atom keys and returns the in-memory map, which uses atom keys. `save` persists that in-memory map. `JSON.encode!/1` turns the atom keys into JSON strings. S6 and S7 assert against the cast result.

**`save` runs in one `repo.transaction/1` with an optimistic `lock_version` check.** The first statement is `UPDATE entities SET lock_version = lock_version + 1 WHERE id = $1::uuid AND lock_version = $2`. Zero rows rolls back with `{:error, :stale}` and writes no component row. Durable dirty keys are then applied in ascending atom order. A present key is upserted. An absent key is deleted. `JSON.encode!/1` and database errors roll the transaction back, and `save` returns `{:error, _}`. `lock_version` and every dirty component row stay as they were before the call. Success returns the snapshot with `lock_version` increased by 1 and an empty dirty set. A dirty set of only transient keys does not open a transaction and does not bump `lock_version`. The `:stale` path is part of the contract. No scenario covers two writers; the QA plan defers that.

**Deleting a durable component removes its row on save.** `delete/2` drops the key from the state map and leaves it in the dirty set. On save, a dirty durable key that is absent from state runs `DELETE FROM entity_components WHERE entity_id = $1::uuid AND key = $2`, including when the row is already absent. A later load does not contain that key.

Database discipline follows the existing repeatable setup. Read the port from `DB_PORT` through `runtime.exs`. Do not write a port default or the literal `5432`. S6–S10 check out `Alchemy.Repo`'s sandbox. `setup_database!/1` has already migrated `alchemy_test` once the new migration exists. S1 and S2 use a separate scratch database, `alchemy_test_entities`, because rolling the migration back on `alchemy_test` would drop the tables under the rest of the suite. Creating or dropping that database refuses a host other than `localhost`, `127.0.0.1`, or a socket directory. Pass migration paths to `Ecto.Migrator` only through variables.

From `apps/alchemy_core`, run a focused file with `mix test test/<file>.exs`. From the umbrella root, the full check is `bin/setup`, then `set -a; . ./.env.worktree; set +a; mix test`, plus `mix compile --warnings-as-errors` and `mix format --check-formatted`. After Task 1 the four new files are red on assertions and every existing test stays green. Later tasks must not weaken Task 1's assertions. This plan edits no code and no tests.

## Contract

Fixed before Task 1 writes tests. Callbacks a component module exports:

- `key() :: atom()`
- `schema_version() :: pos_integer()`
- `persistence() :: :durable | :transient`
- `cast(data :: map()) :: {:ok, map()} | {:error, term()}`
- `upgrade(from_version :: pos_integer(), data :: map()) :: {:ok, map()} | {:error, term()}`

`cast/1` normalises string or atom keys into the in-memory atom-key map. `upgrade/2` steps exactly one version and keeps string keys. The store calls both synchronously in the caller's process.

`Alchemy.Entity.Components` is a struct with `data` (`%{atom => map}`), `modules` (`%{atom => module}`, kept after delete until a successful save drops a deleted key), and `dirty` (`MapSet.t(atom)`).

- `new() :: t()`
- `put(t(), module, data) :: {:ok, t()} | {:error, term()}` replaces that key with `cast/1`. A cast error is returned unchanged and the struct is unchanged.
- `update(t(), module, fun) :: {:ok, t()} | {:error, term()}` when the key is present: `fun` is `(current_in_memory_map -> map)`, and the returned map is passed to `cast/1`. A missing key is `{:error, :missing}`. A cast error leaves the struct unchanged.
- `delete(t(), module) :: {:ok, t()}` removes the key from `data`, keeps `modules[key]`, and adds the key to `dirty`. Deleting a key that is already absent and not dirty returns the same struct.
- `state(t()) :: %{atom => map}` returns `data`.
- `dirty(t()) :: MapSet.t(atom)`
- `restore([{module, cast_data, dirty?}]) :: t()` builds a loaded state and does not call `cast/1`. This is the load path. `put`, `update`, and `delete` are the only validating writes.

`Alchemy.Entity.Store.Snapshot` fields: `id` (canonical UUID string), `type` (string), `parent_id` (string or nil), `owner_plugin` (string or nil), `lock_version` (non-negative integer), `quarantined_at` (`DateTime.t()` or nil), `components` (`Components.t()`).

- `insert(repo, attrs) :: {:ok, Snapshot.t()} | {:error, term()}` with `attrs` requiring `:type` and accepting `:parent_id` and `:owner_plugin` (both default nil). The id comes from `Id.generate/0`. The row is inserted at `lock_version` 0 with `quarantined_at` NULL and empty components. No component rows are written.
- `load(repo, id, modules) :: {:ok, Snapshot.t()} | {:error, Error.t() | :not_found}` reads the entity row and its component rows. Modules are the list the caller supplies. There is no component registry in this task. A row whose `key` string matches no `Atom.to_string(module.key())` is `%Error{reason: :unknown_component}` and the key in the error is that string. For a matched module, while the stored version is below `schema_version/0`, `upgrade/2` runs once per step. A higher stored version is `%Error{reason: :future_schema}`. `{:error, reason}` or a raise from `upgrade/2` or `cast/1` becomes `%Error{entity_id: id, key: module.key(), reason: reason_or_exception}`. `Exception.message/1` contains the entity id and the key. No snapshot is returned: a later row is not applied, and an earlier row is discarded. A component whose version changed is restored dirty. A component already at the current version is restored clean. A module with no row is absent. A missing entity row is `{:error, :not_found}`.
- `save(repo, snapshot) :: {:ok, Snapshot.t()} | {:error, term()}` follows the transaction rules in Global constraints. The upsert writes `module.schema_version/0`, `JSON.encode!/1` of the in-memory data, and `DateTime.utc_now()` truncated to microseconds. Transient keys are skipped. Success clears `dirty` and drops `modules` entries for deleted keys. `:stale` and `{:encode, key, exception}` are the rollback reasons for a missed version and for `JSON.encode!/1`. Any other database error is returned as `{:error, reason}` after rollback.
- `%Alchemy.Entity.Store.Error{entity_id, key, reason}` is an exception. `load` returns it in an error tuple. It does not raise it.

SQL parameters are canonical strings cast in the statement (`$1::uuid`, `$4::jsonb`), the same style as `AlchemyCore.Notifier.Store`. UUID results come back as 16-byte binaries and are converted with `Ecto.UUID.load!/1`. Component `key` is stored with `Atom.to_string/1`.

Migration `Alchemy.Repo.Migrations.CreateEntities`, file `20261207000000_create_entities.exs`, one `change/0`, both tables. `entities.id` is the primary key and has no default.

| Table | Column | Postgres type | Null | Default |
|---|---|---|---|---|
| entities | id | uuid | no | none |
| entities | type | text | no | none |
| entities | parent_id | uuid | yes | none |
| entities | owner_plugin | text | yes | none |
| entities | lock_version | integer | no | 0 |
| entities | quarantined_at | timestamp with time zone | yes | none |
| entity_components | entity_id | uuid | no | none |
| entity_components | key | text | no | none |
| entity_components | schema_version | integer | no | none |
| entity_components | data | jsonb | no | none |
| entity_components | updated_at | timestamp with time zone | no | none |

`entity_components` primary key is `(entity_id, key)` in that order. `parent_id` references `entities(id)` `ON DELETE RESTRICT`. `entity_id` references `entities(id)` `ON DELETE CASCADE`. `owner_plugin` may be null: this task has no plugin id to require.

## Design decisions

### Hand-roll UUIDv7
The generator, the clock seam, and the `:atomics` state are the Global constraints. S3 calls `generate/1` with a clock that returns a fixed millisecond, then asserts `id2 > id1`, so the same-millisecond counter is what the test exercises. A burst of `generate/0` covers a moving clock. **Rejected:** a `uniq` (or other) UUID dependency. Published `uuid7` helpers fill the random section with fresh bytes, so two calls in one millisecond are not ordered and S3 flakes. **Rejected:** `bigserial` and atoms, which D5 already rejects. **Rejected:** a GenServer or an ETS table owned by the caller. The first dies with the supervision tree this task must not change; the second dies with whichever process created it.

### Leave jsonb keys as strings and let cast/1 normalise
Load's only key policy is "do not invent atoms". The component module is the place that knows the in-memory shape, and `cast/1` already has to accept the map a caller passes to `put/3`, so the same function accepts the string-key map from Postgres. **Rejected:** `String.to_atom/1` on load. A stored key would become a permanent atom, and a second key shape would disagree with `cast/1`.

### Save in one transaction, locking the version first
The `UPDATE ... WHERE lock_version = $2` runs before any component write, then durable keys run in ascending order (`:focus` before `:poison`). S10 writes a good row and then a row whose `cast/1` result is `%{value: {:not, :json}}`. A save that commits the first write, or bumps `lock_version` and then fails, leaves a row or a version that Task 1 asserts did not change. **Rejected:** `Ecto.Schema` and `optimistic_lock`. The notifier store already uses `repo.query` inside `repo.transaction`, and a changeset pipeline would add a second jsonb key policy. **Rejected:** bumping `lock_version` after the component writes. A failed later row could commit the earlier ones and still report an error.

### Remember a deleted key until save
The dirty set is keys, which is what S4 and S5 assert. The struct also keeps the module for a deleted key so save can read `persistence/0` and the key string after the data map has dropped it. A put and a delete in the same dirty window stay dirty, and save still issues the `DELETE`. **Rejected:** dropping the key from the dirty set when the in-memory value is gone. Save would then leave a durable row in place, which S9 forbids.

### Scratch database for migration rollback, sandbox for the store
S1 and S2 call `Ecto.Migrator.run/3` up and down on `AlchemyCore.TestEntityStoreRepo` and `alchemy_test_entities`, copying the local-host guard and drop/create pattern from `AlchemyCore.MigrationCase` without taking its database. S6–S10 use `Ecto.Adapters.SQL.Sandbox.checkout(Alchemy.Repo)` and `Alchemy.Repo.query!`, so fixture rows ride the sandbox connection. **Rejected:** rolling the new migration back on `alchemy_test`. That drops `entities` for every other test. **Rejected:** a `parent_id` index in this migration. Nothing here queries children by parent. F4 can add the index with the query.

### The caller passes component modules
`load/3` and the module remembered on the struct are the whole resolution path. F3 owns registration. **Rejected:** an ETS or registry of components in core. It would be a second source of truth ahead of the registration task, and these tests already have the modules in hand.

## Waves

Three waves. Wave 1 is the red tests. Wave 2 has three independent tasks with separate files: ids (S3), the in-memory API (S4, S5), and the migration (S1, S2). Wave 3 is the store (S6–S10). It needs the id generator, the component struct, and the tables.

### Task 1. Write failing entity-store scenarios and fixtures
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/support/component_fixtures.ex, apps/alchemy_core/test/support/entity_store_case.ex, apps/alchemy_core/test/entity_store_migration_test.exs, apps/alchemy_core/test/entity_id_test.exs, apps/alchemy_core/test/entity_components_test.exs, apps/alchemy_core/test/entity_store_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10

**Fixtures.** `AlchemyCore.ComponentFixtures` defines plain modules (no `@behaviour`, so this task compiles before `Alchemy.Component` exists). Each has a catch-all `cast(_) -> {:error, :invalid}` and, unless noted, `upgrade(_, _) -> {:error, :not_versioned}`.

- `Health`: key `:health`, schema 1, `:durable`. `cast` of `%{hp: n}` or `%{"hp" => n}` for a non-negative integer returns `{:ok, %{hp: n}}`. A map without that field returns `{:error, :missing_hp}`.
- `Focus`: key `:focus`, schema 1, `:durable`. `cast` of `:points` / `"points"` for a non-negative integer returns `{:ok, %{points: n}}`. Otherwise `{:error, :invalid}`.
- `Aura`: key `:aura`, schema 1, `:transient`. `cast` of `:name` / `"name"` for a binary returns `{:ok, %{name: name}}`.
- `Versioned`: key `:versioned`, schema 3, `:durable`. `cast` reads `:step` or `"step"` and returns `{:ok, %{step: step}}` for an integer. `upgrade(1, data)` and `upgrade(2, data)` append the from-version to `Process.get(:alchemy_component_fixture_versioned, [])` under that key and return `{:ok, Map.put(data, "step", from + 1)}`. Any other from-version is `{:error, {:bad_version, from}}`.
- `Broken`: key `:broken`, schema 2, `:durable`. `cast` of `%{ok: true}` or `%{"ok" => true}` returns `{:ok, %{ok: true}}`. `upgrade(1, _)` returns `{:error, :cannot_upgrade}`.
- `Poison`: key `:poison`, schema 1, `:durable`. `cast(_)` returns `{:ok, %{value: {:not, :json}}}`.

**Scratch repo.** `AlchemyCore.EntityStoreCase` defines `AlchemyCore.TestEntityStoreRepo` (`use Ecto.Repo`, `otp_app: :alchemy_core`, Postgres). `start_repo!/0` copies `Alchemy.Repo`'s config, sets `database: "alchemy_test_entities"` and `pool: DBConnection.ConnectionPool`, refuses a non-local host, drops and creates that database, and `start_supervised!` the repo. Do not point it at `alchemy_test` or `alchemy_test_migrator`.

**Module lookup.** `entity_id_test.exs`, `entity_components_test.exs`, and `entity_store_test.exs` resolve `Alchemy.Entity.Id`, `Alchemy.Entity.Components`, and `Alchemy.Entity.Store` with `Module.concat/1` and `Code.ensure_loaded?/1`, and fail the assertion when the module is missing. That keeps the suite compiling. The migration test calls `Ecto.Migrator` directly.

**Scenario assertions.** All database cases are `async: false`. The id and components files are `async: true`.

- **S1:** `start_repo!/0`, then `Ecto.Migrator.run(repo, path, :up, all: true)` with `path = Ecto.Migrator.migrations_path(Alchemy.Repo)`. Assert the column set, `data_type`, `is_nullable`, and defaults in the Contract table (`lock_version`'s `column_default` contains `0`; every other `column_default` is nil, so `id` has no database default). Assert `entities` primary key is `id`, `entity_components` primary key is `entity_id` then `key`, `parent_id` references `entities(id)` with delete rule `RESTRICT`, and `entity_components.entity_id` references `entities(id)` with delete rule `CASCADE`.
- **S2:** after S1's up, assert the greatest `schema_migrations.version` is `20261207000000`. `Ecto.Migrator.run(repo, path, :down, step: 1)` returns without raising. That version is gone, `to_regclass('entities')` and `to_regclass('entity_components')` are nil, and `notifier_messages` still exists.
- **S3:** `id1 = generate.(fn -> 1_700_000_000_000 end)` and `id2` from the same clock. `id2 > id1`. Both match `~r/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/`. `Ecto.UUID.dump!/1` of each matches `<<_::48, 7::4, _::12, 2::2, _::62>>`. A burst of 64 `generate./0` values is strictly increasing.
- **S4:** `put` `Health` `%{hp: 10}`, snapshot `state/1` and `dirty/1`, then `put` `Health` `%{}`. The result is `{:error, :missing_hp}`. `state/1` and `dirty/1` are equal to the snapshot.
- **S5:** from `new/0`, `put` `Health` `%{hp: 10}` gives state `%{health: %{hp: 10}}` and dirty `MapSet.new([:health])`. `update` with `fn %{hp: hp} -> %{hp: hp - 1} end` gives `%{health: %{hp: 9}}` and the same dirty set. `put` `Focus` `%{points: 1}` gives both keys in state and dirty `MapSet.new([:health, :focus])`. `delete` `Health` gives state `%{focus: %{points: 1}}` and that same dirty set.
- **S6:** checkout the sandbox. `insert` `%{type: "fixture"}`, `put` `Health` `%{hp: 10}` and `Aura` `%{name: "bright"}`, `save`. `load` with `[Health, Aura]` returns `lock_version` strictly greater than the pre-save value, state `%{health: %{hp: 10}}`, and no `:aura` key.
- **S7:** checkout. `insert` an entity. `Alchemy.Repo.query!` inserts `entity_components` `("versioned", schema_version 1, '{"step": 1}'::jsonb)`. Clear `:alchemy_component_fixture_versioned`. `load` with `[Versioned]` has that process list equal to `[1, 2]`, state `%{versioned: %{step: 3}}`, and `:versioned` dirty. `save`, then query the row: `schema_version` is 3 and the decoded data is `%{"step" => 3}`.
- **S8:** checkout. Insert the entity, then rows `("broken", 1, '{"ok": true}')` and `("focus", 1, '{"points": 2}')`. `load` with `[Broken, Focus]` returns `{:error, error}` where `error.__struct__` is `Alchemy.Entity.Store.Error`, `entity_id` is the id, `key` is `:broken`, and `Exception.message(error)` contains the id and `"broken"`. The result is not an ok tuple.
- **S9:** checkout. `insert`, `put` `Health` `%{hp: 4}`, `save` (the row exists). `delete` `Health`, `save` again. `Repo.get` is not available; `Alchemy.Repo.query!` shows no `entity_components` row for that id and key `"health"`. `load` with `[Health]` has no `:health` in state. `lock_version` is strictly greater than after the first save.
- **S10:** checkout. `insert`, `put` `Focus` `%{points: 1}`, `save`, and record `lock_version` and the focus jsonb `%{"points" => 1}`. `put` `Focus` `%{points: 99}` and `put` `Poison` `%{}`, then `save`. The result is `{:error, _}`. The focus jsonb is still `%{"points" => 1}`, there is no `poison` row, and `lock_version` is unchanged.

Run the four files and expect assertion failures, not compile errors. `mix compile --warnings-as-errors` passes. Run `mix test` from `apps/alchemy_core` and confirm every failure is in those four files.

### Task 2. Add hand-rolled UUIDv7 entity ids
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy/entity/id.ex
**Covers:** S3

Implement `Alchemy.Entity.Id.generate/0` and `generate/1` exactly as in Global constraints. The spin lock is atomic index 1. Index 2 is the last timestamp, index 3 is `rand_a` (0..4095), index 4 is `rand_b` (0..2^62 - 1). Hold the lock across the read, the reseed or increment, and the write. Pack `<<ts::48, 7::4, rand_a::12, 2::2, rand_b::62>>` and return `Ecto.UUID.load!/1` of those bytes.

Run `mix test test/entity_id_test.exs` from `apps/alchemy_core`. It must pass. Then `mix compile --warnings-as-errors`.

### Task 3. Add the component behaviour and in-memory write API
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy/component.ex, apps/alchemy_core/lib/alchemy/entity/components.ex
**Covers:** S4, S5

`Alchemy.Component` is the behaviour with the five callbacks in Contract, each `@callback`, plus a moduledoc that states the string-key upgrade rule and the atom-key `cast/1` result. Do not register components, and do not bump a contract version.

`Alchemy.Entity.Components` implements `new/0`, `put/3`, `update/3`, `delete/2`, `state/1`, `dirty/1`, and `restore/1` exactly as in Contract. `put` and `update` take the key from `module.key()`. `restore/1` stores each module under `module.key()` and sets `dirty` from the flag. Do not call `cast/1` inside `restore/1`.

Run `mix test test/entity_components_test.exs`. It must pass. The fixture file stays free of `@behaviour`.

### Task 4. Add the entities and entity_components migration
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/priv/repo/migrations/20261207000000_create_entities.exs
**Covers:** S1, S2

Add `Alchemy.Repo.Migrations.CreateEntities` with one `change/0` and the columns, keys, nulls, default, and foreign keys in the Contract table. `create table(..., primary_key: false)` and set `primary_key: true` on `entities.id` and on both `entity_components.entity_id` and `entity_components.key`. Use `:map` for `data` and `:timestamptz` for the two timestamps, matching the notifier migration. No `id` default, no `execute/1` that would break reversal, and no index beyond the primary keys and foreign keys.

Run `mix test test/entity_store_migration_test.exs`. It must pass. `repo_config_test.exs` stays green. `mix test` from `apps/alchemy_core` still applies the migration through the existing `setup_database!/1`. Do not edit `test_helper.exs`.

### Task 5. Add snapshot load and save
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2, 3, 4
**Files:** apps/alchemy_core/lib/alchemy/entity/store.ex
**Covers:** S6, S7, S8, S9, S10

Implement `Alchemy.Entity.Store`, `Alchemy.Entity.Store.Snapshot`, and `Alchemy.Entity.Store.Error` in this file, exactly as in Contract. `insert/2` uses `Alchemy.Entity.Id.generate/0`. `load/3` follows the upgrade loop in Contract and builds components with `Components.restore/1`. `save/2` opens `repo.transaction/1` only when some dirty key's module is `:durable`. Inside it, the optimistic `UPDATE` runs first. Then each dirty durable key, in ascending key order, is an upsert when `Map.has_key?(data, key)` and a `DELETE` when it is not. Encode with `JSON.encode!/1` and `repo.rollback({:encode, key, exception})` on `Protocol.UndefinedError` or any other encode exception. Rescue a raised database error inside the transaction the same way, so `save` returns `{:error, _}` and the transaction is already rolled back. A transient-only dirty set returns `{:ok, snapshot}` with those keys cleared from `dirty` and the same `lock_version`, and it does not call `repo.transaction/1`.

`load` and `save` call component functions in the caller's process. Do not spawn a task. Do not start a flush timer. Do not call `Alchemy.Entity`.

Run `mix test test/entity_store_test.exs`. It must pass. From the umbrella root, run `bin/setup`, then `set -a; . ./.env.worktree; set +a; mix test`, `mix compile --warnings-as-errors`, and `mix format --check-formatted`. S1–S10 and the existing tests pass. Review the diff: only the files listed in this plan change, and the T43 files and `entity.ex` are untouched.

## Risks

- **The `:stale` branch has no scenario.** Two processes saving one entity are deferred by the QA plan, because one process owns an entity's writes. The `WHERE lock_version = $2` check is still required. A zero-row update returns `{:error, :stale}` and must not be treated as success.
- **Same-millisecond order depends on the counter, not on the clock.** S3's fixed clock is the check. A generator that reseeds random bits on every call fails that assertion even when both calls share a millisecond.
- **jsonb round-trip changes key types.** S6 and S7 compare the loaded struct to `%{hp: 10}` and `%{step: 3}`. A store that returns Postgrex's string-key map fails those assertions. That is the intended contract.
- **Assumption: Postgrex decodes jsonb objects with string keys.** That is Postgrex's default and the contract `load` relies on. Task 5 confirms it with S7's raw insert of `'{"step": 1}'::jsonb`.
- **S1 and S2 must stay on `alchemy_test_entities`.** `Ecto.Migrator` commits on its own connections. Running `:down` through the sandbox does not protect `alchemy_test`.
- **`restore/1` trusts its caller.** It does not re-validate. Only `load/3`, after a successful `cast/1`, calls it. `put/3` remains the validating write.
