# Plan: Entity store and component behaviour
**Status:** Approved
**Task:** T42 Entity store and component behaviour (#42)
**PRD:** GitHub issue #42@e83c82d

## Global constraints

Source of truth: the acceptance criteria and scope of issue #42, sections 2 and 3 of the architecture proposal on #21 (comment 7491425785), and the approved `qa-plan.md` @ `3995121` (S1–S10). All ten scenarios are automated and not user-facing. No UX document, seed data, throwaway accounts, or sign-off sheet. Scope is the `entities` and `entity_components` tables, app-generated UUIDv7 ids, the `Alchemy.Component` behaviour, the in-process `Alchemy.Entity.Components` write API, and a store that loads through each component's upgrade chain and saves durable snapshots. Out of scope: calling the store from entity `init/1`, background or shutdown flush, rehydration (F4), plugin registration of components and entity types (F3), and component-change events, an event log, or replay (#22).

These facts were checked on this worktree. `Alchemy.Repo` uses `otp_app: :alchemy_core`. Core migrations are the no-op `20261204000000_core_baseline.exs` and `20261205000000_create_notifier_queue.exs`. `apps/alchemy_core/test/test_helper.exs` calls `Alchemy.TestSupport.setup_database!([])`, pauses the notifier, then `ExUnit.start()`. That helper migrates pending core migrations and leaves the SQL sandbox in `:manual` mode. `:test` compiles `test/support`. Runtime deps are `ecto_sql`, `postgrex`, `telemetry`, and `thousand_island`. `mix.lock` pins `ecto` 3.15.0. Jason is optional on that package and is not in the lockfile. There is no UUID package. Elixir on this machine is 1.20.5: `JSON.encode!/1` writes atom keys as JSON strings and raises `Protocol.UndefinedError` for a tuple. `JSON.decode!/1` returns string keys. `repo_config_test.exs` fails the build if `Ecto.Migrator.run/3` is called with a literal path. `AlchemyCore.MigrationCase` already owns the scratch database `alchemy_test_migrator`. `AlchemyCore.Notifier.Store` binds text and casts in SQL (`$n::text::uuid`, `$n::text::jsonb`) and reads jsonb with `payload::text` plus `JSON.decode!/1`.

T43 (container supervision) owns `apps/alchemy_core/lib/alchemy_core/entity/branch.ex`, `apps/alchemy_core/lib/alchemy_core/entity/server.ex`, `apps/alchemy_core/lib/alchemy_core/entity_supervisor.ex`, and a new `Entity.Contents`. Do not create or edit those files. `AlchemyCore.Entity.Id` and `AlchemyCore.Entity.Store` are new files next to them. Do not edit `apps/alchemy_core/lib/alchemy/entity.ex`: its callbacks and moduledoc stay as they are. This plan needs nothing from that behaviour. Do not add a supervision child, and do not change `application.ex`, `test_helper.exs`, `mix.exs`, or runtime config.

**UUIDv7 is `Ecto.UUID.generate(version: 7, precision: :monotonic)`, wrapped by `AlchemyCore.Entity.Id.generate/0`.** D5: the application generates the id. There is no database round trip and the `id` column has no default, including no `gen_random_uuid()`. The wrapper is stateless. It has no `generate/1`, no clock argument, and no `:atomics`, `:persistent_term`, or `:global` of its own. Verified in Ecto 3.15.0: `precision: :monotonic` takes a strictly ascending nanosecond timestamp from the counter `Ecto.Application` installs at start (`:atomics.compare_exchange`, no lock held on a process) and stores the sub-millisecond fraction in `rand_a`. Two back-to-back calls therefore compare in order as canonical strings, including inside one millisecond. `:ecto` is already started by `mix test`. If it is not started, Ecto raises `"Ecto has not been started"`. This task does not install another counter.

**jsonb keys stay strings until `cast/1`.** `load` passes the `JSON.decode!/1` map into `upgrade/2` and then `cast/1`. It never calls `String.to_atom/1`. `upgrade/2` receives and returns string-key maps, one stored version per call. `cast/1` accepts string keys or atom keys and returns the in-memory map, which uses atom keys. `save` persists `JSON.encode!/1` of that in-memory map. S6 and S7 assert against the cast result.

**SQL binds text and casts in the statement.** Jason is not a dependency, and Postgrex's default jsonb coder is Jason. A uuid parameter Postgrex encodes itself must be 16 bytes. Copy `AlchemyCore.Notifier.Store`. Every uuid and jsonb value is an Elixir string. Placeholders are `$n::text::uuid` and `$n::text::jsonb`. The jsonb string is the output of `JSON.encode!/1`. Selects use `id::text`, `parent_id::text`, and `data::text`. Decode `data` with `JSON.decode!/1`. Never pass a map, a 16-byte uuid, or a `DateTime` into `repo.query`. Integers (`lock_version`, `schema_version`) stay Elixir integers. Plain text columns (`type`, `owner_plugin`, `key`) stay Elixir strings. Timestamps are ISO8601 strings cast with `$n::text::timestamptz`, and `quarantined_at` is selected as `quarantined_at::text` (nil, or `{:ok, dt, _offset} = DateTime.from_iso8601(text)`). Task 1's raw inserts and row checks use the same casts. `load/3` runs `Ecto.UUID.cast/1` before any query. `:error` returns `{:error, :not_found}` and does not touch the database. `{:ok, canonical}` is the id used in SQL.

**`save` runs in one `repo.transaction/1` with an optimistic `lock_version` check.** The first statement updates only the version:

```sql
UPDATE entities SET lock_version = lock_version + 1
WHERE id = $1::text::uuid AND lock_version = $2
```

Zero rows rolls back with `{:error, :stale}` and writes no component row. Durable dirty keys are then applied in ascending atom order. A present key is upserted. An absent key is deleted. `save` never writes `parent_id`, `type`, or `owner_plugin`. Use `repo.query/3`, which returns `{:ok, result} | {:error, exception}`. A database error is `repo.rollback({:db, exception})`. The only `rescue` is around `JSON.encode!/1`, and that rolls back `{:encode, key, exception}`. For those statement failures, `save` returns one of `{:ok, snapshot}`, `{:error, :stale}`, `{:error, {:encode, key, exception}}`, or `{:error, {:db, exception}}`. A checkout error or a bug in a component callback can still raise. Success returns the snapshot with `lock_version` increased by 1 and an empty dirty set. A dirty set of only transient keys does not open a transaction and does not bump `lock_version`. The `:stale` path is part of the contract. No scenario covers two writers; the QA plan defers that.

**`lock_version` versions the component snapshot.** Only `AlchemyCore.Entity.Store.save/2` increments it. Later writers that change other columns on `entities` (F5 reparenting, F4 quarantine) take `SELECT … FOR UPDATE` and must not bump `lock_version`. The `parent_id`, `type`, and `owner_plugin` fields on a snapshot are informational and may lag the database until the next `load/3`.

**Deleting a durable component removes its row on save.** `delete/2` drops the key from the state map and leaves it in the dirty set. On save, a dirty durable key that is absent from state runs `DELETE FROM entity_components WHERE entity_id = $1::text::uuid AND key = $2`, including when the row is already absent. A later load does not contain that key.

Database discipline follows the existing repeatable setup. Read the port from `DB_PORT` through `runtime.exs`. Do not write a port default or the literal `5432`. S6–S10 check out `Alchemy.Repo`'s sandbox. `setup_database!/1` has already migrated `alchemy_test` once the new migration exists. S1 and S2 use a separate scratch database, `alchemy_test_entities`, because rolling the migration back on `alchemy_test` would drop the tables under the rest of the suite. Creating or dropping that database refuses a host other than `localhost`, `127.0.0.1`, or a socket directory. Pass migration paths to `Ecto.Migrator` only through variables.

From `apps/alchemy_core`, run a focused file with `mix test test/<file>.exs`. From the umbrella root, the full check is `bin/setup`, then `set -a; . ./.env.worktree; set +a; mix test`, plus `mix compile --warnings-as-errors` and `mix format --check-formatted`. After Task 1 the four new files are red on assertions and every existing test stays green. Later tasks must not weaken Task 1's assertions. This plan edits no code and no tests.

## Contract

Fixed before Task 1 writes tests. Callbacks a component module exports:

- `key() :: atom()`
- `schema_version() :: pos_integer()`
- `persistence() :: :durable | :transient`
- `cast(data :: map()) :: {:ok, map()} | {:error, term()}`
- `upgrade(from_version :: pos_integer(), data :: map()) :: {:ok, map()} | {:error, term()}`

`cast/1` normalises string or atom keys into the in-memory atom-key map. `upgrade/2` steps exactly one version and keeps string keys. The store calls both synchronously in the caller's process. Do not move jsonb encodability into `put/3` or `cast/1`. A tuple that `JSON.encode!/1` cannot encode is still a successful `put` and a failing `save`.

`owner_plugin` is the owning plugin's id. `type` is the type name. F3's entity type key `{owner, name}` is the pair `(owner_plugin, type)`. Either column may be null in this task, because nothing here registers plugins. Component keys are stored with `Atom.to_string/1`. F3 must reject two component registrations whose `Atom.to_string(key)` collides, including across plugins. This task does not.

`Alchemy.Entity.Components` is a struct with `data` (`%{atom => map}`), `modules` (`%{atom => module}`, kept after delete until a successful save drops a deleted key), and `dirty` (`MapSet.t(atom)`). `dirty` is the persistence record only. #22 hooks `put/3`, `update/3`, and `delete/2` at the call, and does not reconstruct events from `dirty`.

- `new() :: t()`
- `put(t(), module, data) :: {:ok, t()} | {:error, term()}` replaces that key with `cast/1`. A cast error is returned unchanged and the struct is unchanged.
- `update(t(), module, fun) :: {:ok, t()} | {:error, term()}` when the key is present: `fun` is `(current_in_memory_map -> map)`, and the returned map is passed to `cast/1`. A missing key is `{:error, :missing}`. A cast error leaves the struct unchanged.
- `delete(t(), module) :: {:ok, t()}` removes the key from `data`, keeps `modules[key]`, and adds the key to `dirty`. Deleting a key that is already absent and not dirty returns the same struct.
- `state(t()) :: %{atom => map}` returns `data`.
- `dirty(t()) :: MapSet.t(atom)`
- `restore([{module, cast_data, dirty?}]) :: t()` builds a loaded state and does not call `cast/1`. This is the load path. `put`, `update`, and `delete` are the only validating writes.

`AlchemyCore.Entity.Id.generate() :: String.t()` returns `Ecto.UUID.generate(version: 7, precision: :monotonic)`.

`AlchemyCore.Entity.Store.Snapshot` fields: `id` (canonical UUID string), `type` (string), `parent_id` (string or nil), `owner_plugin` (string or nil), `lock_version` (non-negative integer), `quarantined_at` (`DateTime.t()` or nil), `components` (`Alchemy.Entity.Components.t()`). `parent_id`, `type`, and `owner_plugin` on a snapshot loaded earlier may lag the row. Only `save/2` changes `lock_version`.

`insert/2` and `save/2` use the `repo` argument and share the caller's connection. They do not open a second connection. Ecto does not wrap a nested `repo.transaction/1` in a savepoint: the inner function runs directly, an inner rollback aborts the whole outer transaction, and any failed statement aborts the Postgres transaction until the caller rolls it back (`Ecto.Repo` docs on nested transactions). Inside a caller's transaction, any `{:error, _}` from `insert/2` or `save/2`, including `:stale`, means that transaction is aborted and the caller must roll it back. Returning those errors instead of raising only makes the error shape predictable. Partial recovery would later need per-query `mode: :savepoint`. This task does not use that. F3 spawn and F4 batching may still wrap these calls.

- `insert(repo, attrs) :: {:ok, Snapshot.t()} | {:error, {:db, exception}}` with `attrs` requiring `:type` and accepting `:parent_id` and `:owner_plugin` (both default nil). The id comes from `AlchemyCore.Entity.Id.generate/0`. One `repo.query/3` inserts the row at `lock_version` 0 with `quarantined_at` NULL and empty components. No component rows are written. A failed statement is `{:error, {:db, exception}}`. A checkout error can still raise.
- `load(repo, id, modules) :: {:ok, Snapshot.t()} | {:error, Error.t() | :not_found | {:db, exception}}`. `Ecto.UUID.cast/1` runs first. `:error` is `{:error, :not_found}` with no query. A missing row is `{:error, :not_found}`. `%Error{}` is only a data fault: `:unknown_component`, `:future_schema`, or an `upgrade/2` or `cast/1` failure. A database error is `{:error, {:db, exception}}` and is not an `%Error{}`. Modules are the list the caller supplies. There is no component registry in this task. A row whose `key` string matches no `Atom.to_string(module.key())` is `%Error{reason: :unknown_component}` and the key in the error is that string. The whole load fails. F4 may later add an `unknown: :preserve` option. That option is additive: the default stays fail-the-load. For a matched module, while the stored version is below `schema_version/0`, `upgrade/2` runs once per step. A higher stored version is `%Error{reason: :future_schema}`. `{:error, reason}` or a raise from `upgrade/2` or `cast/1` becomes `%Error{entity_id: id, key: module.key(), reason: reason_or_exception}`. `Exception.message/1` contains the entity id and the key. No snapshot is returned: a later row is not applied, and an earlier row is discarded. A component whose version changed is restored dirty. A component already at the current version is restored clean. A module with no row is absent. The two reads, the entity row and its component rows, run outside a transaction and rely on the one-writer-per-entity rule.
- `save(repo, snapshot) :: {:ok, Snapshot.t()} | {:error, :stale | {:encode, atom, exception} | {:db, exception}}` follows the transaction rules in Global constraints. The closed set is those three error shapes. The upsert writes `module.schema_version/0`, `JSON.encode!/1` of the in-memory data as `$n::text::jsonb`, and an ISO8601 `updated_at`. Transient keys are skipped. Success clears `dirty` and drops `modules` entries for deleted keys. The `UPDATE` changes `lock_version` only.
- `%AlchemyCore.Entity.Store.Error{entity_id, key, reason}` is an exception. `load` returns it in an error tuple for a data fault. It does not raise it, and a database failure is not this struct.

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

`entity_components` primary key is `(entity_id, key)` in that order. `parent_id` references `entities(id)` with `on_delete: :nothing` (`ON DELETE NO ACTION`). `entity_id` references `entities(id)` with `on_delete: :delete_all` (`ON DELETE CASCADE`).

## Design decisions

### Wrap Ecto's monotonic UUIDv7
`AlchemyCore.Entity.Id.generate/0` is the one-line call in Global constraints. S3 calls it twice back to back and asserts `id2 > id1`, then checks the version nibble, the variant bits, and a strictly increasing burst of 64. Ecto owns the counter. **Rejected:** a hand-rolled generator with a spin lock in `:persistent_term`. Killing the process that holds the lock wedges the node. **Rejected:** `precision: :millisecond`. That reseeds random bits on every call, so two ids in one millisecond do not compare in call order and S3 flakes. **Rejected:** a UUID hex package. Ecto 3.15.0 already generates version 7. **Rejected:** `bigserial` and atoms, which D5 already rejects.

### Bind text and cast in SQL
The notifier store is the pattern, and the casts are in Global constraints. `JSON.decode!/1` is what keeps keys as strings. **Rejected:** `$1::uuid` or `$1::jsonb` with a binary or a map. Postgrex would encode the uuid itself and would encode jsonb with Jason, which this project does not depend on. **Rejected:** `Ecto.UUID.load!/1` on a query result. The select already returns text.

### Leave jsonb keys as strings and let cast/1 normalise
Load's only key policy is "do not invent atoms". The component module is the place that knows the in-memory shape, and `cast/1` already has to accept the map a caller passes to `put/3`, so the same function accepts the string-key map from `JSON.decode!/1`. **Rejected:** `String.to_atom/1` on load. A stored key would become a permanent atom. **Rejected:** checking `JSON.encode!/1` inside `put/3`. S4 and S5 are the cast contract. An unencodable value stays a successful write and fails at `save`, which is the poison case in Risks.

### Save in one transaction, locking the version first
The `UPDATE ... WHERE lock_version = $2` runs before any component write and is the only column that statement sets. Durable keys then run in ascending order (`:focus` before `:poison`). S10 writes a good row and then a row whose `cast/1` result is `%{value: {:not, :json}}`. `repo.query/3` plus `repo.rollback/1` returns `{:error, {:encode, :poison, _}}` and leaves the earlier row and the version unchanged. **Rejected:** `Ecto.Schema` and `optimistic_lock`. The notifier store already uses `repo.query` inside `repo.transaction`. **Rejected:** `repo.query!/3` and a `rescue` around database errors. A failed statement returns `{:error, {:db, exception}}`. A checkout error or a component bug can still raise. **Rejected:** bumping `lock_version` from reparenting or quarantine. Those writers lock the row with `SELECT … FOR UPDATE` and leave the snapshot version to `save/2`.

### Remember a deleted key until save
The dirty set is keys, which is what S4 and S5 assert. The struct also keeps the module for a deleted key so save can read `persistence/0` and the key string after the data map has dropped it. A put and a delete in the same dirty window stay dirty, and save still issues the `DELETE`. **Rejected:** dropping the key from the dirty set when the in-memory value is gone. Save would then leave a durable row in place, which S9 forbids. **Rejected:** treating `dirty` as the event log for #22. A collapsed set cannot tell a put from an update. #22 subscribes at the write call.

### Scratch database for migration rollback, sandbox for the store
S1 and S2 call `Ecto.Migrator.run/3` up and down on `AlchemyCore.TestEntityStoreRepo` and `alchemy_test_entities`. Copy `AlchemyCore.MigrationCase`: `Application.put_env(:alchemy_core, AlchemyCore.TestEntityStoreRepo, config)` and then `start_supervised!`. S6–S10 use `Ecto.Adapters.SQL.Sandbox.checkout(Alchemy.Repo)` and `Alchemy.Repo.query/3` on that checkout. `entity_store_test.exs` is `async: true`. The migration file is `async: false`. **Rejected:** rolling the new migration back on `alchemy_test`. That drops `entities` for every other test. **Rejected:** a `parent_id` index in this migration. Nothing here queries children by parent. F4 can add the index with the query. **Rejected:** `on_delete: :restrict` on `parent_id`. `on_delete: :nothing` is `NO ACTION`, which is what S1 asserts. Cascade remains on `entity_components.entity_id` only.

### The caller passes component modules
`load/3` and the module remembered on the struct are the whole resolution path. F3 owns registration, and it rejects duplicate `Atom.to_string(key)` values there. **Rejected:** an ETS or registry of components in core. It would be a second source of truth ahead of the registration task, and these tests already have the modules in hand.

## Waves

Three waves. Wave 1 is the red tests. Wave 2 has three independent tasks with separate files: the id wrapper (S3), the in-memory API (S4, S5), and the migration (S1, S2). Wave 3 is the store (S6–S10). It needs the id wrapper, the component struct, and the tables.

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

**Scratch repo.** `AlchemyCore.EntityStoreCase` defines `AlchemyCore.TestEntityStoreRepo` (`use Ecto.Repo`, `otp_app: :alchemy_core`, Postgres). `start_repo!/0` copies `Alchemy.Repo`'s config, sets `database: "alchemy_test_entities"` and `pool: DBConnection.ConnectionPool`, refuses a non-local host, drops and creates that database, calls `Application.put_env(:alchemy_core, AlchemyCore.TestEntityStoreRepo, config)`, and then `start_supervised!` the repo. Do not point it at `alchemy_test` or `alchemy_test_migrator`.

**Module lookup.** `entity_id_test.exs`, `entity_components_test.exs`, and `entity_store_test.exs` resolve `AlchemyCore.Entity.Id`, `Alchemy.Entity.Components`, and `AlchemyCore.Entity.Store` with `Module.concat/1` and `Code.ensure_loaded?/1`, and fail the assertion when the module is missing. That keeps the suite compiling. The migration test calls `Ecto.Migrator` directly.

**Scenario assertions.** `entity_store_migration_test.exs` is `async: false`. `entity_id_test.exs`, `entity_components_test.exs`, and `entity_store_test.exs` are `async: true`. Store tests check out the sandbox in `setup`. Raw SQL uses `repo.query`, with uuid and jsonb parameters as strings and casts `$n::text::uuid` and `$n::text::jsonb`. Reads select `id::text`, `parent_id::text`, and `data::text`, and decode data with `JSON.decode!/1`.

- **S1:** `start_repo!/0`, then `Ecto.Migrator.run(repo, path, :up, all: true)` with `path = Ecto.Migrator.migrations_path(Alchemy.Repo)`. Assert the column set, `data_type`, `is_nullable`, and defaults in the Contract table (`lock_version`'s `column_default` contains `0`; every other `column_default` is nil, so `id` has no database default). Assert `entities` primary key is `id`, `entity_components` primary key is `entity_id` then `key`, `parent_id` references `entities(id)` with delete rule `NO ACTION`, and `entity_components.entity_id` references `entities(id)` with delete rule `CASCADE`.
- **S2:** after the up, assert `20261207000000` is present in `schema_migrations`. Do not assert it is the greatest version. `Ecto.Migrator.run(repo, path, :down, to: 20261207000000)` with `path` still a variable returns without raising. That version is gone, `to_regclass('entities')` and `to_regclass('entity_components')` are nil, and `notifier_messages` still exists. In Ecto 3.15, `:down` with `:to` includes the given version (`version >= target`) and stops before older ones.
- **S3:** `id1 = generate.()` and `id2 = generate.()` with no argument and no delay. `id2 > id1`. Both match `~r/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/`. `Ecto.UUID.dump!/1` of each matches `<<_::48, 7::4, _::12, 2::2, _::62>>`. A burst of 64 `generate.()` values is strictly increasing.
- **S4:** `put` `Health` `%{hp: 10}`, snapshot `state/1` and `dirty/1`, then `put` `Health` `%{}`. The result is `{:error, :missing_hp}`. `state/1` and `dirty/1` are equal to the snapshot.
- **S5:** from `new/0`, `put` `Health` `%{hp: 10}` gives state `%{health: %{hp: 10}}` and dirty `MapSet.new([:health])`. `update` with `fn %{hp: hp} -> %{hp: hp - 1} end` gives `%{health: %{hp: 9}}` and the same dirty set. `put` `Focus` `%{points: 1}` gives both keys in state and dirty `MapSet.new([:health, :focus])`. `delete` `Health` gives state `%{focus: %{points: 1}}` and that same dirty set.
- **S6:** `insert` `%{type: "fixture"}`, `put` `Health` `%{hp: 10}` and `Aura` `%{name: "bright"}`, `save`. `load` with `[Health, Aura]` returns `lock_version` strictly greater than the pre-save value, state `%{health: %{hp: 10}}`, and no `:aura` key. `load` of `"not-a-uuid"` returns `{:error, :not_found}`.
- **S7:** `insert` an entity. `query` inserts `entity_components` with `$1::text::uuid`, key `"versioned"`, `schema_version` 1, and `$4::text::jsonb` bound to `~s({"step":1})`. Clear `:alchemy_component_fixture_versioned`. `load` with `[Versioned]` has that process list equal to `[1, 2]`, state `%{versioned: %{step: 3}}`, and `:versioned` dirty. `save`, then select `schema_version, data::text`: the version is 3 and `JSON.decode!/1` of the text is `%{"step" => 3}`.
- **S8:** Insert the entity, then rows for `"broken"` at version 1 with jsonb `{"ok":true}` and `"focus"` at version 1 with jsonb `{"points":2}`, using the same text casts. `load` with `[Broken, Focus]` returns `{:error, error}` where `error.__struct__` is `AlchemyCore.Entity.Store.Error`, `entity_id` is the id, `key` is `:broken`, and `Exception.message(error)` contains the id and `"broken"`. The result is not an ok tuple.
- **S9:** `insert`, `put` `Health` `%{hp: 4}`, `save` (the row exists). `delete` `Health`, `save` again. `query` shows no `entity_components` row for that id (`$1::text::uuid`) and key `"health"`. `load` with `[Health]` has no `:health` in state. `lock_version` is strictly greater than after the first save.
- **S10:** `insert`, `put` `Focus` `%{points: 1}`, `save`, and record `lock_version` and `JSON.decode!(data_text)` equal to `%{"points" => 1}`. `put` `Focus` `%{points: 99}` and `put` `Poison` `%{}`, then `save`. The result is `{:error, {:encode, :poison, _}}`. The focus jsonb is still `%{"points" => 1}`, there is no `poison` row, and `lock_version` is unchanged.

Run the four files and expect assertion failures, not compile errors. `mix compile --warnings-as-errors` passes. Run `mix test` from `apps/alchemy_core` and confirm every failure is in those four files.

### Task 2. Wrap Ecto's monotonic UUIDv7
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy_core/entity/id.ex
**Covers:** S3

Implement `AlchemyCore.Entity.Id.generate/0` as `Ecto.UUID.generate(version: 7, precision: :monotonic)`. No other public function. No module state.

Run `mix test test/entity_id_test.exs` from `apps/alchemy_core`. It must pass. Then `mix compile --warnings-as-errors`. Do not edit `branch.ex`, `server.ex`, or `entity_supervisor.ex`.

### Task 3. Add the component behaviour and in-memory write API
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy/component.ex, apps/alchemy_core/lib/alchemy/entity/components.ex
**Covers:** S4, S5

`Alchemy.Component` is the behaviour with the five callbacks in Contract, each `@callback`, plus a moduledoc that states the string-key upgrade rule and the atom-key `cast/1` result. Do not register components, and do not bump a contract version. Do not reject unencodable terms in `cast/1` beyond the fixture's own field checks.

`Alchemy.Entity.Components` implements `new/0`, `put/3`, `update/3`, `delete/2`, `state/1`, `dirty/1`, and `restore/1` exactly as in Contract. `put` and `update` take the key from `module.key()`. `restore/1` stores each module under `module.key()` and sets `dirty` from the flag. Do not call `cast/1` inside `restore/1`.

Run `mix test test/entity_components_test.exs`. It must pass. The fixture file stays free of `@behaviour`.

### Task 4. Add the entities and entity_components migration
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/priv/repo/migrations/20261207000000_create_entities.exs
**Covers:** S1, S2

Add `Alchemy.Repo.Migrations.CreateEntities` with one `change/0` and the columns, keys, nulls, default, and foreign keys in the Contract table. `create table(..., primary_key: false)` and set `primary_key: true` on `entities.id` and on both `entity_components.entity_id` and `entity_components.key`. `parent_id` uses `references(:entities, type: :uuid, on_delete: :nothing)`. `entity_components.entity_id` uses `on_delete: :delete_all`. Use `:map` for `data` and `:timestamptz` for the two timestamps, matching the notifier migration. No `id` default, no `execute/1` that would break reversal, and no index beyond the primary keys and foreign keys.

Run `mix test test/entity_store_migration_test.exs`. It must pass. `repo_config_test.exs` stays green. `mix test` from `apps/alchemy_core` still applies the migration through the existing `setup_database!/1`. Do not edit `test_helper.exs`.

### Task 5. Add snapshot load and save
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2, 3, 4
**Files:** apps/alchemy_core/lib/alchemy_core/entity/store.ex
**Covers:** S6, S7, S8, S9, S10

Implement `AlchemyCore.Entity.Store`, `AlchemyCore.Entity.Store.Snapshot`, and `AlchemyCore.Entity.Store.Error` in this file, exactly as in Contract. `insert/2` uses `AlchemyCore.Entity.Id.generate/0` and one `repo.query/3`. `load/3` casts the id with `Ecto.UUID.cast/1`, follows the upgrade loop in Contract, and builds components with `Alchemy.Entity.Components.restore/1`. Selects use `id::text`, `parent_id::text`, `data::text`, and `quarantined_at::text`. `save/2` opens `repo.transaction/1` only when some dirty key's module is `:durable`. Inside it, the optimistic `UPDATE` runs first and sets only `lock_version`. Then each dirty durable key, in ascending key order, is an upsert when `Map.has_key?(data, key)` and a `DELETE` when it is not. Encode with `JSON.encode!/1` and `repo.rollback({:encode, key, exception})` on `Protocol.UndefinedError` or any other encode exception. That is the only `rescue`. `{:error, exception}` from `repo.query/3` becomes `repo.rollback({:db, exception})`. A transient-only dirty set returns `{:ok, snapshot}` with those keys cleared from `dirty` and the same `lock_version`, and it does not call `repo.transaction/1`.

`load` and `save` call component functions in the caller's process. Do not spawn a task. Do not start a flush timer. Do not call `Alchemy.Entity`. Do not edit `branch.ex`, `server.ex`, or `entity_supervisor.ex`.

Run `mix test test/entity_store_test.exs`. It must pass. From the umbrella root, run `bin/setup`, then `set -a; . ./.env.worktree; set +a; mix test`, `mix compile --warnings-as-errors`, and `mix format --check-formatted`. S1–S10 and the existing tests pass. Review the diff: only the files listed in this plan change, and the T43 files and `entity.ex` are untouched.

## Risks

- **The `:stale` branch has no scenario.** Two processes saving one entity are deferred by the QA plan, because one process owns an entity's writes. The `WHERE lock_version = $2` check is still required. A zero-row update returns `{:error, :stale}` and must not be treated as success. F5 and F4 must not bump `lock_version` when they update other columns. They lock the row with `SELECT … FOR UPDATE`.
- **Jason is not a dependency. Never let Postgrex encode or decode jsonb.** Its default jsonb coder is Jason, and a uuid it encodes itself must be 16 raw bytes. Every uuid and jsonb value in this task is text in, text out, cast in SQL, matching `AlchemyCore.Notifier.Store`. `JSON.encode!/1` and `JSON.decode!/1` are the only JSON codec.
- **`{:encode, key, exception}` is a poison save.** `put/3` accepts it, and the transaction then refuses every later flush of that entity, because the dirty set is saved atomically. F4 treats this error as a quarantine candidate. This task does not quarantine and does not drop the key to make the rest of the snapshot save.
- **An unknown component fails the whole load.** A stored key with no module in the caller's list returns `%Error{reason: :unknown_component}` and no snapshot. F4 may add `unknown: :preserve`. That option is additive. The default remains fail-the-load, so a typo cannot drop a row.
- **`dirty` is persistence-only.** It collapses put, update, and delete of one key into one entry so save knows what to write. #22 hooks `put/3`, `update/3`, and `delete/2` at write time. Replaying `dirty` would miss which call happened.
- **`insert/2` and `save/2` share the caller's transaction.** F3 spawn and F4's batch flush may wrap them in `repo.transaction/1`. Ecto does not nest a savepoint: an inner rollback aborts the whole outer transaction, and a failed statement aborts the Postgres transaction anyway (`25P02` until the caller rolls back). Any `{:error, _}` from `insert/2` or `save/2`, including `:stale`, means the caller's transaction is aborted and must be rolled back. Returning the listed errors instead of raising only makes the error shape predictable. Partial recovery would later need per-query `mode: :savepoint`. Not in this task.
- **S1 and S2 must stay on `alchemy_test_entities`.** `Ecto.Migrator` commits on its own connections. Running `:down` through the sandbox does not protect `alchemy_test`.
- **`restore/1` trusts its caller.** It does not re-validate. Only `load/3`, after a successful `cast/1`, calls it. `put/3` remains the validating write.
