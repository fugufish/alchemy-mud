# Plan: Ecto repo and plugin-provided migrations
**Status:** Draft
**Task:** T33 Ecto repo and plugin-provided migrations (#33)
**PRD:** GitHub issue #33@7ab32f4

## Global constraints

Source of truth: the acceptance criteria and scope of issue #33 and the approved `qa-plan.md` @ `64e6f3a` (S1–S6). All six scenarios are automated and not user-facing, so no UX document or sign-off accounts are needed. Scope comes from the issue. Ecto is a core dependency. Plugins use the shared `Alchemy.Repo` and define no repos of their own. A manifest may declare a migrations source. The core migrator runs core and configured plugin migrations in dependency order: up, rollback, and status. The work adds Mix tasks and a release task that does not need Mix. Test setup runs migrations, and the SQL sandbox must work. Version collisions must name both owners. Core's own tables are core migrations. Out of scope: multiple databases, per-plugin repos or schemas, and hot install.

These facts were verified on this worktree. `Alchemy.Repo` exists with `otp_app: :alchemy_core`. `apps/alchemy_core/priv/repo/migrations/` exists and is empty. `config/runtime.exs` reads `DB_PORT` with no default, raises for a non-local `DB_HOST`, and sets no pool. `test_helper.exs` contains only `ExUnit.start()`. `AlchemyCore.PluginLoader.load/1` returns `{:ok, %{ids: ordered_ids, ...}}` in Kahn order and calls `Application.load/1` only for configured apps. Test fixture plugins are in-memory application specs (`AlchemyCore.TestFixtures.spec/1`) with no lib or priv directory. `repo_config_test.exs` scans `mix.exs`, `config/**`, `apps/*/lib/**`, and `apps/*/priv/**`, and fails on any of these:

- a `DB_PORT` default or the literal `5432`
- `Ecto.Migrator.run(<repo>, ` followed by a literal `"`, `[`, `~`, `Path.`, or `Application.app_dir`
- `Ecto.Migrator.with_repo(...priv`
- `priv: "`

It also asserts `Ecto.Migrator.migrations_path(Alchemy.Repo) == Application.app_dir(:alchemy_core, "priv/repo/migrations")`. Production code must therefore pass migration paths to `Ecto.Migrator` only through variables, and it must keep `:priv` unset. `ecto_sql`'s `migrations_for/1` searches each directory recursively for `**/*.{ex,exs}`, takes the version from a leading integer followed by `_`, and warns on and skips `.ex` files. The collision scan must use exactly the same rules.

T30 is being developed in parallel in a sibling worktree, so coordinate as follows. Do not edit `registration.ex`, `event_bus.ex`, or `plugin_loader.ex`; this plan needs no loader accessor. Do not reorder or add children in `application.ex`, and do not run migrations at boot (T29 rule). The only manifest change is one additive field.

Database discipline: every test, helper, and script takes the port from `DB_PORT` (environment or `.env.worktree`) through the existing `runtime.exs` repo config, with no default and no literal port. Anything that creates, drops, or migrates a database must first check that the repo host is `localhost`, `127.0.0.1`, or a socket directory, and refuse otherwise. Setup must be committed, repeatable, and idempotent.

From the umbrella root, run `bin/setup`, then `set -a; . ./.env.worktree; set +a; mix test`. Also run `mix compile --warnings-as-errors` and `mix format --check-formatted`. Run focused files from `apps/<app>` with `mix test test/<file>.exs`. After Task 1, the six new scenario files must be red, and every existing test must stay green. Later tasks must not weaken Task 1's assertions. This plan includes no code or test edits.

## Contract

This API is fixed before Task 1 writes tests.

- **Manifest.** `Alchemy.Plugin.Manifest` gains `migrations: nil` and type `migrations: Path.t() | nil`. The value `nil` means the plugin app's `priv/repo/migrations`. A relative string resolves against `Application.app_dir(app)`. An absolute string is used as written. `PluginLoader` does not validate this field; the migrator does.
- **Owners.** Core's owner atom is `:alchemy_core`, and its source is always `Ecto.Migrator.migrations_path(Alchemy.Repo)`, whichever repo the migrator receives. A plugin's owner is its manifest `id`.
- `AlchemyCore.Migrator.configured_plugins/0` returns `Application.get_env(:alchemy_runtime, :plugins, [])`.
- `AlchemyCore.Migrator.sources(apps) :: {:ok, [%{owner: atom, path: Path.t()}]} | {:error, Error.t()}`. Core comes first, followed by plugins in `PluginLoader.load(apps)` id order. It reads each configured app's `:plugin_manifest` module to get `migrations`. If the default directory is missing, or the app has no lib directory (an in-memory app), the plugin contributes no source. An explicit path that is not a directory is an error. A value that is neither nil nor a binary is an error.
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

### Migrate the test database in `test_helper`
`test_helper.exs` first checks that the host is local. It then loads the `:sandbox` fixture spec, runs `AlchemyCore.Migrator.up(Alchemy.Repo, [TestFixtures.app(:sandbox)], log: false)` while the pool is still in the sandbox's default `:auto` mode, and sets `Ecto.Adapters.SQL.Sandbox.mode(Alchemy.Repo, :manual)` before `ExUnit.start()`. `config/runtime.exs` adds `pool: Ecto.Adapters.SQL.Sandbox` only when `config_env() == :test`. Up runs only pending migrations, so repeated runs are idempotent. **Rejected:** a `test` alias that runs `alchemy.migrate`. The fixture plugin is an in-memory app spec that a separate Mix task cannot see.

### S3 release fixtures over rpc
The S3 test drops and recreates a dedicated `alchemy_release_migrate` database after the local-host check, builds the release, and boots it as a daemon with `RELEASE_NODE=alchemy_migrate_<DB_PORT>` and `POSTGRES_DB=alchemy_release_migrate`. One `bin/alchemy rpc` expression then does the following:

1. Calls `Code.compile_string/1` on two manifest modules, `A` and `B` with B requiring A. Their `migrations` fields point to the absolute `apps/alchemy_core/test/fixtures/migrations/mig_a|mig_b` paths.
2. Loads in-memory app specs for them.
3. Sets `:alchemy_runtime, :plugins`.
4. Calls `Alchemy.Release.migrate()`.
5. Prints the `schema_migrations` versions.

**Rejected:** packaging fixture plugins into the prod release, because test code would ship in `alchemy`. Also rejected: reading the plugin list from a new environment variable, which is a product change outside scope.

## Waves

Four waves. Wave 1 fixes the red tests. Wave 2 adds the manifest field, the core baseline, and the migrator. Wave 3 has two independent tasks with separate files: test setup and sandbox (S5), and the Mix and release entry points (S3, S6). Wave 4 adds the docs and runs the final full suite.

### Task 1. Write failing migration scenarios and fixtures
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/support/fixture_plugins.ex, apps/alchemy_core/test/support/migration_case.ex, apps/alchemy_core/test/fixtures/migrations/mig_a/20000102000000_create_fixture_mig_a_items.exs, apps/alchemy_core/test/fixtures/migrations/mig_b/20000101000000_create_fixture_mig_b_items.exs, apps/alchemy_core/test/fixtures/migrations/mig_c/20000103000000_create_fixture_mig_c_items.exs, apps/alchemy_core/test/fixtures/migrations/collide_a/20000104000000_create_fixture_collide_a_items.exs, apps/alchemy_core/test/fixtures/migrations/collide_b/20000104000000_create_fixture_collide_b_items.exs, apps/alchemy_core/test/fixtures/migrations/rb_a/20990102000000_create_fixture_rb_a_items.exs, apps/alchemy_core/test/fixtures/migrations/rb_b/20990101000000_create_fixture_rb_b_items.exs, apps/alchemy_core/test/fixtures/migrations/sandbox/20000105000000_create_fixture_sandbox_items.exs, apps/alchemy_core/test/migrator_order_test.exs, apps/alchemy_core/test/migrator_unlisted_test.exs, apps/alchemy_core/test/migrator_version_collision_test.exs, apps/alchemy_core/test/sandbox_isolation_test.exs, apps/alchemy_core/test/migrator_rollback_test.exs, apps/alchemy_runtime/test/release_migrate_test.exs
**Covers:** S1, S2, S3, S4, S5, S6

**Fixtures.** Extend `AlchemyCore.TestFixtures` with eight manifest modules: `mig_a`, `mig_b` (requires `:mig_a`), `mig_c`, `collide_a`, `collide_b`, `rb_a`, `rb_b` (requires `:rb_a`), and `sandbox`. Each sets `migrations: Path.expand("../fixtures/migrations/<name>", __DIR__)`. `manifest/2` adds `:migrations` to the struct fields only when the option is given, so the existing T2 fixtures build unchanged before the field exists. Each migration file defines a uniquely named module under `AlchemyCore.TestFixtures.Migrations.*` and creates one `fixture_<name>_items` table. `collide_a` and `collide_b` share version `20000104000000` but use different module names.

**Version choices.** The versions are chosen to sort against dependency order:
- `mig_b` (`20000101…`) is lower than `mig_a` (`20000102…`), and both are lower than core's baseline (`20261204…`). Version-only sorting would therefore run B, then A, then core.
- `mig_b`'s table has a foreign key to `fixture_mig_a_items`, so running B before A fails for real.
- `rb_a` (`20990102…`) is higher than `rb_b`, so S6's newest version belongs to the plugin that runs *earlier*.

**Scratch repo.** `migration_case.ex` defines `AlchemyCore.TestScratchRepo` and a `reset_scratch_db!/0` helper as described in Design decisions. The helper refuses a non-local host and starts the repo with `start_supervised`. Resolve `AlchemyCore.Migrator` and `Alchemy.Release` through `Module.concat` at runtime, so a missing module is an assertion failure rather than a compile error.

**Scenario assertions:**
- **S1:** for configured `[mig_b, mig_a]` and for `[mig_a, mig_b]`, `up` returns owners `[:alchemy_core, :mig_a, :mig_b]` in that order, and all three versions are in `schema_migrations`.
- **S2:** with `mig_c` loaded but only `[mig_a]` configured, `sources/1` lists no `mig_c` path, `20000103000000` is not applied, and `fixture_mig_c_items` does not exist.
- **S4:** `up` returns a `:version_collision` error with owners `:collide_a` and `:collide_b` and the version. The message contains both IDs and the version. No `schema_migrations` row or fixture table exists afterwards.
- **S5:** two tests each call `Sandbox.checkout(Alchemy.Repo)`, assert `fixture_sandbox_items` is empty, and then insert a row. Whichever test runs second proves isolation.
- **S6:** with `:alchemy_runtime, :plugins` set to `[rb_a, rb_b]` and restored in `on_exit`, run `Mix.Task.rerun("alchemy.migrate", ["--repo", "AlchemyCore.TestScratchRepo", "--quiet"])`. Record the maximum version, `20990102000000`. Then rerun `alchemy.rollback --step 1`. Assert that only that row is gone, that core and `rb_b` rows remain, and that `fixture_rb_a_items` is dropped. Assert that `alchemy.migrations` output (captured with `capture_io`) shows that version as down with owner `rb_a`.
- **S3:** follows the rpc design and `release_smoke_test.exs`'s build/poll/stop pattern. Assert that the core baseline, `mig_a`, and `mig_b` versions are present.

All new DB tests use `async: false`. They must be red now; existing suites stay green.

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

### Task 3. Migrate the test database and enable the SQL sandbox
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2
**Files:** config/runtime.exs, apps/alchemy_core/test/test_helper.exs, apps/alchemy_core/test/repo_config_test.exs
**Covers:** S5

**Config.** Add `pool: Ecto.Adapters.SQL.Sandbox` to the repo config in `runtime.exs`, for `config_env() == :test` only. Keep the existing `DB_PORT` and host logic byte-for-byte except for that addition.

**test_helper.** Implement the `test_helper.exs` sequence in Design decisions: local-host guard, load the `:sandbox` fixture, `Migrator.up` with a match on `{:ok, _}`, `:manual` mode, then `ExUnit.start()`. A failure must stop the suite with the migrator's error message.

**Existing test.** In `repo_config_test.exs`, the "DB_PORT set" test should check out a sandbox connection before `query!`. That is the only edit; the assertions do not change. Peer-based T2 tests copy the repo env into peers, and a peer's sandbox pool stays in `:auto` mode, so confirm they stay green.

Run `sandbox_isolation_test.exs` twice with different `--seed` values. Then run the full `alchemy_core` suite twice in a row to prove idempotent setup.

### Task 4. Add Mix tasks and the release entry point
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2
**Files:** apps/alchemy_core/lib/mix/tasks/alchemy.migrate.ex, apps/alchemy_core/lib/mix/tasks/alchemy.rollback.ex, apps/alchemy_core/lib/mix/tasks/alchemy.migrations.ex, apps/alchemy_core/lib/alchemy/release.ex
**Covers:** S3, S6

**Mix tasks.** Implement the three tasks exactly as specified in Contract. Each calls `Mix.Task.run("app.config")`, resolves `--repo` with `Module.concat`, and runs the migrator inside `Ecto.Migrator.with_repo/3`. Make the tasks `@recursive true` and have them do nothing in umbrella children other than `:alchemy_core`, so they work both from the umbrella root and from `apps/alchemy_core`. Verify both locations by hand.

**Release.** `Alchemy.Release` must not reference `Mix`.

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
- the test setup (migrations in `test_helper`, `Sandbox.checkout` in plugin tests)

**Final validation.** Run `bin/setup`, then `set -a; . ./.env.worktree; set +a; mix test` for the full umbrella, along with `mix compile --warnings-as-errors` and `mix format --check-formatted`. S1–S6 and all existing tests must pass. Review the complete diff to confirm that only the files listed in this plan changed and that the T30 coordination rules held.

## Risks

- **Ownership comes from the filesystem.** If a plugin is removed from the list after its migrations were applied, those versions show as `:unknown` in status. Rollback then refuses to step past them, with `:missing_migration_file`, until the plugin is reconfigured. This is intentional for v1.
- **Assumption: migrating under the sandbox pool.** Task 3 assumes that migrating through the sandbox pool in `:auto` mode, as Phoenix projects do, works from `test_helper`. If it fails, start a short-lived non-sandbox repo instance for the migration step. Do not change the contract.
- **Assumption: running Mix tasks from the umbrella root.** Task 4 assumes `@recursive` makes the tasks callable from the umbrella root. It must verify this by hand.
- **Two release tests share the build path.** Both build `_build/prod/rel/alchemy`. They are `async: false` modules in the same app with distinct node names, and each stops its daemon in `on_exit`.
- **Module-redefinition warnings.** Ecto recompiles migration `.exs` files on every run, so scratch tests may log these warnings. Fixture module names must stay unique across all fixtures.
