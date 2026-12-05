# Plan: Ecto repo and plugin-provided migrations
**Status:** Approved
**Task:** T33 Ecto repo and plugin-provided migrations (#33)
**PRD:** GitHub issue #33@7ab32f4

## Global constraints

Source of truth: the acceptance criteria and scope of issue #33 and the approved `qa-plan.md` @ `64e6f3a` (S1–S6). All six scenarios are automated and not user-facing, so no UX document or sign-off accounts are needed. Two test locations differ from the approved QA plan. S5 runs from a real plugin app, `apps/alchemy_fixture_plugin/test/sandbox_isolation_test.exs`, rather than from `apps/alchemy_core`. S3 invokes `bin/alchemy_plugin_fixture eval` rather than `bin/alchemy rpc`. Both changes tighten the acceptance criteria (AC5: "mix test in a plugin app"; AC3: no Mix and migrations shipped in the release). The controller may want the QA plan's Test column updated to match. Scope comes from the issue. Ecto is a core dependency. Plugins use the shared `Alchemy.Repo` and define no repos of their own. A manifest may declare a migrations source. The core migrator runs core and configured plugin migrations in dependency order: up, rollback, and status. The work adds Mix tasks and a release task that does not need Mix. Test setup runs migrations, and the SQL sandbox must work. Version collisions must name both owners. Core's own tables are core migrations. Out of scope: multiple databases, per-plugin repos or schemas, and hot install.

These facts were verified on this worktree. `Alchemy.Repo` exists with `otp_app: :alchemy_core`. `apps/alchemy_core/priv/repo/migrations/` exists and is empty. `config/runtime.exs` reads `DB_PORT` with no default, raises for a non-local `DB_HOST`, and sets no pool. `test_helper.exs` contains only `ExUnit.start()`. `AlchemyCore.PluginLoader.load/1` returns `{:ok, %{ids: ordered_ids, ...}}` in Kahn order and calls `Application.load/1` only for configured apps. Test fixture plugins are in-memory application specs (`AlchemyCore.TestFixtures.spec/1`) with no lib or priv directory. `repo_config_test.exs` scans `mix.exs`, `config/**`, `apps/*/lib/**`, and `apps/*/priv/**`, and fails on any of these:

- a `DB_PORT` default or the literal `5432`
- `Ecto.Migrator.run(<repo>, ` followed by a literal `"`, `[`, `~`, `Path.`, or `Application.app_dir`
- `Ecto.Migrator.with_repo(...priv`
- `priv: "`

It also asserts `Ecto.Migrator.migrations_path(Alchemy.Repo) == Application.app_dir(:alchemy_core, "priv/repo/migrations")`. Production code must therefore pass migration paths to `Ecto.Migrator` only through variables, and it must keep `:priv` unset. `ecto_sql`'s `migrations_for/1` searches each directory recursively for `**/*.{ex,exs}`, takes the version from a leading integer followed by `_`, and warns on and skips `.ex` files. The collision scan must use exactly the same rules.

T30 is being developed in parallel in a sibling worktree, so coordinate as follows. Do not edit `registration.ex`, `event_bus.ex`, or `plugin_loader.ex`; this plan needs no loader accessor. Do not reorder or add children in `application.ex`, and do not run migrations at boot (T29 rule). The only manifest change is one additive field.

**Fixture plugin app.** This plan adds a test fixture umbrella app, `apps/alchemy_fixture_plugin`. It is a real plugin package. Its `mix.exs` `project/0` carries the standard umbrella child keys used by `apps/alchemy_core/mix.exs`: `build_path: "../../_build"`, `config_path: "../../config/config.exs"`, `deps_path: "../../deps"`, and `lockfile: "../../mix.lock"`. With these keys, `mix test` run inside the app loads the umbrella's `config/config.exs` and `config/runtime.exs` (`DB_PORT`, local-host guard, test sandbox pool). It also depends on `{:alchemy_core, in_umbrella: true}`, sets `env: [plugin_manifest: AlchemyFixturePlugin.Manifest]`, has no `mod`, and ships one migration in its own `priv/repo/migrations`. It has three verified effects on the rest of the umbrella:

- **`alchemy` release:** unchanged. The root `releases/0` lists `applications` explicitly (`alchemy_runtime`, `alchemy_core`), so an unlisted umbrella app is not included. `release_smoke_test.exs`'s assertions, including the empty plugin list and the ten child IDs, still hold.
- **Plugin config:** unchanged. `config :alchemy_runtime, :plugins, []` stays as is, so the fixture app is never a configured plugin during normal boot.
- **Tooling:** umbrella-root `mix test`, `mix compile`, and `mix format` (whose `apps/*/...` globs already match) all include the app.

Its moduledoc marks it as a test fixture that is not part of the `alchemy` release.

Database discipline: every test, helper, and script takes the port from `DB_PORT` (environment or `.env.worktree`) through the existing `runtime.exs` repo config, with no default and no literal port. Anything that creates, drops, or migrates a database must first check that the repo host is `localhost`, `127.0.0.1`, or a socket directory, and refuse otherwise. Setup must be committed, repeatable, and idempotent.

From the umbrella root, run `bin/setup`, then `set -a; . ./.env.worktree; set +a; mix test`. Also run `mix compile --warnings-as-errors` and `mix format --check-formatted`. Run focused files from `apps/<app>` with `mix test test/<file>.exs`. After Task 1, the six new scenario files must be red, and every existing test must stay green. Later tasks must not weaken Task 1's assertions. This plan includes no code or test edits.

## Contract

This API is fixed before Task 1 writes tests.

- **Manifest.** `Alchemy.Plugin.Manifest` gains `migrations: nil` and type `migrations: Path.t() | nil`. The value `nil` means the plugin app's `priv/repo/migrations`. A relative string resolves against `Application.app_dir(app)`. An absolute string is used as written. `PluginLoader` does not validate this field; the migrator does.
- **Owners.** Core's owner atom is `:alchemy_core`, and its source is always `Ecto.Migrator.migrations_path(Alchemy.Repo)`, whichever repo the migrator receives. A plugin's owner is its manifest `id`.
- `AlchemyCore.Migrator.configured_plugins/0` returns `Application.get_env(:alchemy_runtime, :plugins, [])`.
- `AlchemyCore.Migrator.sources(apps) :: {:ok, [%{owner: atom, path: Path.t()}]} | {:error, Error.t()}`. Core comes first, followed by plugins in `PluginLoader.load(apps)` id order. It reads each configured app's `:plugin_manifest` module to get `migrations`. Resolution depends on the manifest's `migrations` value:

- **`nil` (default):** the source is `Application.app_dir(app, "priv/repo/migrations")`. The plugin contributes no source when that directory does not exist, or when `app_dir` cannot be resolved because the app has no lib directory (an in-memory app). This is the only skip.
- **Absolute string:** the path is used as written, whether or not the app has a lib directory.
- **Relative string:** the path resolves against `Application.app_dir(app)`. If the app has no lib directory, that is an `{:invalid_migrations_source, value}` error.
- **Explicit path that is not an existing directory:** `{:missing_migrations_dir, path}`.
- **Any value other than nil or a binary:** `{:invalid_migrations_source, value}`.

In-memory fixture apps with absolute paths (Task 1) therefore contribute their sources.
- `AlchemyCore.Migrator.up(repo, apps, opts \\ []) :: {:ok, [%{owner: atom, version: integer}]} | {:error, Error.t()}`. The result lists migrations in execution order. `opts` accepts `log:`.
- `AlchemyCore.Migrator.rollback(repo, apps, opts \\ []) :: {:ok, [%{owner, version}]} | {:error, Error.t()}`. The `step:` option defaults to 1.
- `AlchemyCore.Migrator.status(repo, apps) :: {:ok, [%{version: integer, name: String.t(), owner: atom | :unknown, status: :up | :down}]} | {:error, Error.t()}`. Entries are sorted by version.
- `%AlchemyCore.Migrator.Error{reason, owners: [atom], version: integer | nil}` is an exception. Its reasons are:
  - `{:plugin_load, %AlchemyCore.PluginLoader.Error{}}`
  - `:version_collision`
  - `{:invalid_migrations_source, term}`
  - `{:missing_migrations_dir, path}`
  - `:missing_migration_file`

  The `:version_collision` message reads `migration version <v> is declared by both <owner1> and <owner2>`.
- **Repo lifecycle.** `up`, `rollback`, and `status` assume `repo` is already started. Mix tasks and `Alchemy.Release` wrap them in `Ecto.Migrator.with_repo/3`. `ecto_sql` treats `{:error, {:already_started, _}}` as success, so with_repo also works on a running node.
- **Mix tasks.** The tasks are `mix alchemy.migrate [--repo Mod] [--quiet]`, `mix alchemy.rollback [--repo Mod] [--step N] [--quiet]`, and `mix alchemy.migrations [--repo Mod]`. The default repo is `Alchemy.Repo`, and the default apps are `configured_plugins/0`. `alchemy.migrations` prints one line per version: status, version, owner, and name. Each task raises `Mix.Error` with the error message on `{:error, _}`.
- **Plugin test setup.** `Alchemy.TestSupport.setup_database!(apps)` lives in `apps/alchemy_core/lib/alchemy/test_support.ex`, in lib, so plugin apps that depend on core can call it from their `test_helper.exs`. It runs these steps in order:
  1. Raise unless `Alchemy.Repo`'s configured `:pool` is `Ecto.Adapters.SQL.Sandbox`, so it is unusable outside test config.
  2. Raise unless the repo host is `localhost`, `127.0.0.1`, or a socket directory.
  3. `Ecto.Adapters.SQL.Sandbox.mode(Alchemy.Repo, :auto)`. An earlier umbrella app's helper may have left the pool in `:manual` mode within the same VM.
  4. `AlchemyCore.Migrator.up(Alchemy.Repo, apps, log: false)`, raising the `Error` on failure.
  5. `Ecto.Adapters.SQL.Sandbox.mode(Alchemy.Repo, :manual)`.

  It returns `:ok`, and is idempotent because `up` applies only pending migrations. Plugin tests then call `Ecto.Adapters.SQL.Sandbox.checkout(Alchemy.Repo)` in `setup`.
- **Release.** `Alchemy.Release.migrate/0`, `rollback/1` (step, default 1), and `migrations/0` call `Application.load/1` on `:alchemy_core` and `:alchemy_runtime`, treating already-loaded as success. They then run under `with_repo` with no Mix calls. They return `{:ok, result}` and raise the `Error` on failure.

## Design decisions

### Run once per source, in dependency order
`up` calls `Ecto.Migrator.run(repo, path, :up, all: true)` once per source: core first, then plugins in loader order. **Rejected:** one multi-path `run`. Ecto re-sorts by version across paths, so dependency order would break whenever versions interleave, which is the QA risk for S1.

### Roll back by global version
`rollback` collects every source path into a variable and calls `Ecto.Migrator.run(repo, paths, :down, step: n)`. This reverts the highest applied versions, which is the "most recent" definition accepted by S6. Before calling Ecto, it uses `Ecto.Migrator.migrations(repo, paths)` to check that each of the top `n` applied versions has a file in a configured source. If one does not, it returns `:missing_migration_file` with that version. **Rejected:** reverse-dependency-order rollback. It needs an applied-order log that Ecto does not record, and the QA plan defines "most recent" by version.

### Derive owners from file location
Before up, rollback, or status, the migrator scans every source with Ecto's rules and builds a map from version to owner. A second owner for the same version is a `:version_collision`, which aborts before any migration runs and also covers core against a plugin. `status` gets owners from this map; an applied version with no file is `:unknown`. This confirms the brief's assumption: `schema_migrations` needs no schema change or owner column. **Rejected:** an owner table or column. It is extra core schema, duplicates the filesystem, and needs its own migration. The limitation is recorded under Risks.

### Add a no-op core baseline (controller decision)
Add `apps/alchemy_core/priv/repo/migrations/20261204000000_core_baseline.exs` with module `Alchemy.Repo.Migrations.CoreBaseline`, whose `change/0` does nothing. It fixes core's path and gives core a version that S1 and S3 can assert. #4 adds real tables later. **Rejected:** inventing a core table now; injecting a test-only core path, which would weaken S1 and S3.

### Use a scratch repo for migrator scenarios
S1, S2, S4, and S6 run against `AlchemyCore.TestScratchRepo`, a test/support module defined as `use Ecto.Repo, otp_app: :alchemy_core, adapter: Ecto.Adapters.Postgres`. Its config is copied at runtime from `Application.get_env(:alchemy_core, Alchemy.Repo)`, with `database: "alchemy_test_migrator"` and `pool: DBConnection.ConnectionPool`. Each test drops and recreates that database (after the local-host check) and starts the repo with `start_supervised`. **Rejected:** migrating inside the sandboxed `alchemy_test`. The migration runner uses separate processes and DDL, so tests would interfere with each other and could not begin from a clean database.

### Core-provided test setup, exercised from a real plugin app
`config/runtime.exs` adds `pool: Ecto.Adapters.SQL.Sandbox` only when `config_env() == :test`. Two `test_helper.exs` files call `Alchemy.TestSupport.setup_database!/1`:

- **Core's helper:** calls `setup_database!([])`, which migrates core only, and then calls `ExUnit.start()`.
- **The fixture plugin app's helper:** calls `setup_database!([:alchemy_fixture_plugin])` and then `ExUnit.start()`. This applies core's migrations, then the plugin's migration from its default `priv/repo/migrations`, and S5 runs from that app.

The helper lives in core's `lib` because a dependent app cannot see `apps/alchemy_core/test/support`. **Rejected:** keeping setup only in core's `test_helper`. That does not test AC5's "mix test in a plugin app". Also rejected: a `test` alias that runs `mix alchemy.migrate`. It migrates only configured plugins, and the configured list is `[]` in test.

### S3 uses a fixture release that contains the plugin
Root `mix.exs` gains a second release, used only by the test:

```elixir
alchemy_plugin_fixture: [applications: [alchemy_runtime: :permanent, alchemy_core: :permanent, alchemy_fixture_plugin: :load]]
```

The `alchemy` release is unchanged. This release ships the fixture plugin's code, manifest, and `priv/repo/migrations` inside the release.

The S3 test runs these steps:

1. Drop and recreate a dedicated `alchemy_release_migrate` database, after the local-host check.
2. Run `MIX_ENV=prod mix release alchemy_plugin_fixture --overwrite`.
3. Run a single `bin/alchemy_plugin_fixture eval` with `POSTGRES_DB=alchemy_release_migrate` and the inherited `DB_PORT`. `eval` boots no application and has no Mix, matching how operators run migrations.

The eval expression does the following:

1. Calls `Application.load(:alchemy_runtime)`, then sets `:alchemy_runtime, :plugins` to `[:alchemy_fixture_plugin]`.
2. Calls `Alchemy.Release.migrate()`.
3. Prints, as an encoded term after a marker, `AlchemyCore.Migrator.sources(AlchemyCore.Migrator.configured_plugins())` and `Alchemy.Release.migrations()`.

The test asserts three things:

- The plugin's source path lies under `_build/prod/rel/alchemy_plugin_fixture/lib/alchemy_fixture_plugin-*/priv/repo/migrations`, which proves the migration shipped with the release.
- The core baseline and the fixture plugin's version are both `:up`.
- The owners are `:alchemy_core` and `:fixture_plugin`.

The only runtime injection is the plugin list. The shared umbrella config has a single `:plugins` value, and that value must stay `[]` for the `alchemy` release. **Rejected:** compiling fixture manifests over rpc against files in the checkout, which does not prove that migrations ship. Also rejected: a per-release config or a `PLUGINS` environment variable, which are product config changes outside scope.

## Waves

Four waves. Wave 1 fixes the red tests. Wave 2 adds the manifest field, the core baseline, and the migrator. Wave 3 has two independent tasks with separate files: the core test-support helper and sandbox (S5), and the Mix tasks, release entry point, and fixture release (S3, S6). Wave 4 adds the docs and runs the final full suite.

### Task 1. Write failing migration scenarios and fixtures
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/support/fixture_plugins.ex, apps/alchemy_core/test/support/migration_case.ex, apps/alchemy_core/test/fixtures/migrations/mig_a/20000102000000_create_fixture_mig_a_items.exs, apps/alchemy_core/test/fixtures/migrations/mig_b/20000101000000_create_fixture_mig_b_items.exs, apps/alchemy_core/test/fixtures/migrations/mig_c/20000103000000_create_fixture_mig_c_items.exs, apps/alchemy_core/test/fixtures/migrations/collide_a/20000104000000_create_fixture_collide_a_items.exs, apps/alchemy_core/test/fixtures/migrations/collide_b/20000104000000_create_fixture_collide_b_items.exs, apps/alchemy_core/test/fixtures/migrations/rb_a/20990102000000_create_fixture_rb_a_items.exs, apps/alchemy_core/test/fixtures/migrations/rb_b/20990101000000_create_fixture_rb_b_items.exs, apps/alchemy_core/test/migrator_order_test.exs, apps/alchemy_core/test/migrator_unlisted_test.exs, apps/alchemy_core/test/migrator_version_collision_test.exs, apps/alchemy_core/test/migrator_rollback_test.exs, apps/alchemy_fixture_plugin/mix.exs, apps/alchemy_fixture_plugin/lib/alchemy_fixture_plugin/manifest.ex, apps/alchemy_fixture_plugin/priv/repo/migrations/20261204000100_create_fixture_plugin_notes.exs, apps/alchemy_fixture_plugin/test/test_helper.exs, apps/alchemy_fixture_plugin/test/sandbox_isolation_test.exs, apps/alchemy_runtime/test/release_migrate_test.exs
**Covers:** S1, S2, S3, S4, S5, S6

**Fixtures.** Extend `AlchemyCore.TestFixtures` with seven in-memory manifest modules: `mig_a`, `mig_b` (requires `:mig_a`), `mig_c`, `collide_a`, `collide_b`, `rb_a`, and `rb_b` (requires `:rb_a`). Each sets `migrations: Path.expand("../fixtures/migrations/<name>", __DIR__)`. `manifest/2` adds `:migrations` to the struct fields only when the option is given, so the existing T2 fixtures build unchanged before the field exists. Each migration file defines a uniquely named module under `AlchemyCore.TestFixtures.Migrations.*` and creates one `fixture_<name>_items` table. `collide_a` and `collide_b` share version `20000104000000` but use different module names.

**Version choices.** The versions are chosen to sort against dependency order:
- `mig_b` (`20000101…`) is lower than `mig_a` (`20000102…`), and both are lower than core's baseline (`20261204…`). Version-only sorting would therefore run B, then A, then core.
- `mig_b`'s table has a foreign key to `fixture_mig_a_items`, so running B before A fails for real.
- `rb_a` (`20990102…`) is higher than `rb_b`, so S6's newest version belongs to the plugin that runs *earlier*.

**Scratch repo.** `migration_case.ex` defines `AlchemyCore.TestScratchRepo` and a `reset_scratch_db!/0` helper as described in Design decisions. The helper refuses a non-local host and starts the repo with `start_supervised`. Resolve `AlchemyCore.Migrator` and `Alchemy.Release` through `Module.concat` at runtime, so a missing module is an assertion failure rather than a compile error.

**Scenario assertions:**
- **S1:** for configured `[mig_b, mig_a]` and for `[mig_a, mig_b]`, `up` returns owners `[:alchemy_core, :mig_a, :mig_b]` in that order, and all three versions are in `schema_migrations`.
- **S2:** with `mig_c` loaded but only `[mig_a]` configured, `sources/1` lists no `mig_c` path, `20000103000000` is not applied, and `fixture_mig_c_items` does not exist.
- **S4:** `up` returns a `:version_collision` error with owners `:collide_a` and `:collide_b` and the version. The message contains both IDs and the version. No `schema_migrations` row or fixture table exists afterwards.
- **S5 (fixture plugin app):** build `apps/alchemy_fixture_plugin` as described under Global constraints. Its manifest is `id: :fixture_plugin`, with `migrations` left at its default. Its migration module `AlchemyFixturePlugin.Repo.Migrations.CreateFixturePluginNotes` creates `fixture_plugin_notes`. Its `test_helper.exs` calls `Alchemy.TestSupport.setup_database!([:alchemy_fixture_plugin])`, resolved with `Module.concat` and `apply/3`, followed by `ExUnit.start()`. Until Task 3, the helper fails with an undefined-module error, so this app is red. In `sandbox_isolation_test.exs` (`async: false`), `setup` checks out a sandbox connection. One test asserts that the app ran under the umbrella config, checking three things:

- `Alchemy.Repo.config()[:port] == String.to_integer(System.fetch_env!("DB_PORT"))`
- `Alchemy.Repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox`
- `Application.get_env(:alchemy_core, :ecto_repos) == [Alchemy.Repo]`

Another test asserts that `schema_migrations` contains both the core baseline `20261204000000` and `20261204000100`, and that `fixture_plugin_notes` exists. Two more tests each assert the table is empty and then insert a row, so whichever runs second proves isolation. Run it from `apps/alchemy_fixture_plugin` with `mix test`.
- **S6:** with `:alchemy_runtime, :plugins` set to `[rb_a, rb_b]` and restored in `on_exit`, run `Mix.Task.rerun("alchemy.migrate", ["--repo", "AlchemyCore.TestScratchRepo", "--quiet"])`. Record the maximum version, `20990102000000`. Then rerun `alchemy.rollback --step 1`. Assert that only that row is gone, that core and `rb_b` rows remain, and that `fixture_rb_a_items` is dropped. Assert that `alchemy.migrations` output (captured with `capture_io`) shows that version as down with owner `rb_a`.
- **S3:** follows the fixture-release design in Design decisions, reusing `release_smoke_test.exs`'s `System.cmd` build pattern with `eval` in place of daemon and rpc. Assert the plugin source path is inside the release, and that the core baseline and plugin versions are `:up` with owners `:alchemy_core` and `:fixture_plugin`.

All new DB tests use `async: false`. They must be red now, and the `alchemy_core` and `alchemy_runtime` suites' existing tests must stay green. Run `mix compile --warnings-as-errors` from the umbrella root to confirm that the new umbrella app compiles in `:test` and `:prod`.

### Task 2. Add the manifest field, core baseline, and migrator
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy/plugin/manifest.ex, apps/alchemy_core/lib/alchemy_core/migrator.ex, apps/alchemy_core/priv/repo/migrations/20261204000000_core_baseline.exs
**Covers:** S1, S2, S4

**Manifest.** Add the `migrations: nil` field, its type, and a moduledoc note. No other manifest changes.

**Migrator.** Implement `AlchemyCore.Migrator` and its `Error` exactly as specified in Contract:
- **sources:** `PluginLoader.load/1` provides validation and order; wrap a loader error as `{:plugin_load, err}`. Then resolve each configured app's manifest `migrations`.
- **Collision scan:** use Ecto's discovery rules (recursive `**/*.{ex,exs}`, integer prefix followed by `_`, `.exs` only). Run it before any migration.
- **up:** run once per source.
- **rollback:** one call to the global `:down`, guarded against missing files.
- **status:** use `Ecto.Migrator.migrations/2` plus the version-to-owner map.

Pass paths only through variables, and do not use `:priv`. Add the no-op core baseline migration.

Run `migrator_order_test.exs`, `migrator_unlisted_test.exs`, and `migrator_version_collision_test.exs`; they must be green. Also run `repo_config_test.exs`, whose source scan must still pass, and the T2 plugin tests. Then run `mix compile --warnings-as-errors`.

### Task 3. Add core test support and enable the SQL sandbox
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2
**Files:** config/runtime.exs, apps/alchemy_core/lib/alchemy/test_support.ex, apps/alchemy_core/test/test_helper.exs, apps/alchemy_core/test/repo_config_test.exs
**Covers:** S5

**Config.** Add `pool: Ecto.Adapters.SQL.Sandbox` to the repo config in `runtime.exs`, for `config_env() == :test` only. Keep the existing `DB_PORT` and host logic byte-for-byte except for that addition.

**Helper.** Implement `Alchemy.TestSupport.setup_database!/1` exactly as specified in Contract, including the pool and local-host guards and the `:auto` → migrate → `:manual` sequence. A failure must stop the suite with the migrator's error message.

**Core test setup.** Core's `test_helper.exs` calls `setup_database!([])` before `ExUnit.start()`.

**Existing test.** In `repo_config_test.exs`, the "DB_PORT set" test should check out a sandbox connection before `query!`. That is the only edit; the assertions do not change. Peer-based T2 tests copy the repo env into peers, and a peer's sandbox pool stays in `:auto` mode, so confirm they stay green.

**Validation.**
1. From `apps/alchemy_fixture_plugin`, run `mix test` twice, with two different `--seed` values. It must be green both times, which shows both isolation and idempotent setup.
2. Run the full `alchemy_core` suite twice in a row.
3. Run `mix test` from the umbrella root, which runs core's helper before the plugin app's helper in one VM, to confirm the `:auto` reset works.

### Task 4. Add Mix tasks and the release entry point
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2
**Files:** mix.exs, apps/alchemy_core/lib/mix/tasks/alchemy.migrate.ex, apps/alchemy_core/lib/mix/tasks/alchemy.rollback.ex, apps/alchemy_core/lib/mix/tasks/alchemy.migrations.ex, apps/alchemy_core/lib/alchemy/release.ex
**Covers:** S3, S6

**Mix tasks.** Implement the three tasks exactly as specified in Contract. Each calls `Mix.Task.run("app.config")`, resolves `--repo` with `Module.concat`, and runs the migrator inside `Ecto.Migrator.with_repo/3`. Make the tasks `@recursive true` and have them do nothing in umbrella children other than `:alchemy_core`, so they work both from the umbrella root and from `apps/alchemy_core`. Verify both locations by hand.

**Release.** `Alchemy.Release` must not reference `Mix`. In root `mix.exs`, add the `alchemy_plugin_fixture` release from Design decisions next to `alchemy`, and leave `alchemy` byte-identical.

Run `migrator_rollback_test.exs` and `apps/alchemy_runtime/test/release_migrate_test.exs` (S3), then `release_smoke_test.exs` to confirm the two release tests do not collide. Finish with `mix compile --warnings-as-errors`.

### Task 5. Document plugin migrations and run the full suite
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 2, 3, 4
**Files:** README.md
**Covers:** S1, S2, S3, S4, S5, S6

**README.** Add a "Plugin migrations" section covering:
- the manifest `migrations` field and its default
- the core-then-dependency order, with no migrations at boot
- rollback by highest version
- collision errors that name both owners
- `mix alchemy.migrate`, `mix alchemy.rollback --step N`, and `mix alchemy.migrations`
- `bin/alchemy eval "Alchemy.Release.migrate()"` for releases
- plugin test setup: call `Alchemy.TestSupport.setup_database!([:my_plugin])` in `test_helper.exs`, then `Ecto.Adapters.SQL.Sandbox.checkout(Alchemy.Repo)` in `setup`. Point to `apps/alchemy_fixture_plugin` as the worked example.

**Final validation.** Run `bin/setup`, then `set -a; . ./.env.worktree; set +a; mix test` for the full umbrella, along with `mix compile --warnings-as-errors` and `mix format --check-formatted`. S1–S6 and all existing tests must pass. Review the complete diff to confirm that only the files listed in this plan changed and that the T30 coordination rules held.

## Risks

- **Ownership comes from the filesystem.** If a plugin is removed from the list after its migrations were applied, those versions show as `:unknown` in status. Rollback then refuses to step past them, with `:missing_migration_file`, until the plugin is reconfigured. This is intentional for v1.
- **Assumption: migrating under the sandbox pool.** `setup_database!` assumes that migrating through the sandbox pool in `:auto` mode works, as it does in Phoenix projects, and that switching back to `:auto` is allowed after another app's helper set `:manual`. If either fails, migrate through a short-lived non-sandbox repo instance inside the helper. Do not change the helper's contract.
- **Assumption: plugin-list injection in the release.** S3 assumes that calling `put_env` after `Application.load(:alchemy_runtime)` during `eval` survives `Alchemy.Release`'s own load call, which returns already-loaded. Task 4 must verify this.
- **The fixture app is a product-tree artifact.** `apps/alchemy_fixture_plugin` is compiled in every environment and is part of the `alchemy_plugin_fixture` release, but it is excluded from `alchemy`. If `alchemy`'s `applications` list is ever removed, the fixture would ship. `release_smoke_test.exs`'s exact `apps` and `plugins` assertions would catch that.
- **Assumption: running Mix tasks from the umbrella root.** Task 4 assumes `@recursive` makes the tasks callable from the umbrella root. It must verify this by hand.
- **Release builds.** Both release tests compile into `_build/prod`, but they write to different release directories: `rel/alchemy` and `rel/alchemy_plugin_fixture`. S3 starts no daemon.
- **Module-redefinition warnings.** Ecto recompiles migration `.exs` files on every run, so scratch tests may log these warnings. Fixture module names must stay unique across all fixtures.
