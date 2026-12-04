# Plan: Core umbrella and runtime composition skeleton
**Status:** Draft
**Task:** T29 Core umbrella and runtime composition skeleton (#29)
**PRD:** GitHub issue #29@4473e5f

## Global constraints

QA plan: `qa-plan.md` @ `0d7d46d`. Scenarios S1–S6 are all automated and none are user-facing. No UX doc, no sign-off accounts, and no `.maestro/signoff/*.local.json`. The only credentials are the throwaway local Postgres role supplied through the environment.

Verified on this worktree: the tree at `4473e5f` has no application code; Elixir is 1.20.5 and OTP is 29.1.3 (stdlib 8.1.2); `.env.worktree` holds `DB_PORT` (assigned per worktree; do not copy the current value into the repo); Postgres is not running until setup; `docker` and `psql` are installed. `mix test` is the suite command.

`alchemy_runtime` is the composition app. The umbrella root release names it so `mix release` at the root builds a bootable system. Core starts the ordered infrastructure tree. Runtime reads an explicit plugin list and owns no game rules. Loader behavior stays in #2.

### Umbrella layout

Create `apps/alchemy_core` and `apps/alchemy_runtime` under an umbrella whose `apps_path` is `"apps"`. Leave that directory able to gain `apps/alchemy_web` (#1) and `apps/alchemy_protocol_*` (#5) later. Do not create those apps, and do not add Phoenix or Thousand Island.

Rejected: a single Mix project. The architecture comment on #28 ("Repository and startup") fixes an umbrella so web and protocol apps can appear as siblings without folding them into core.

### Release composition

Define one release, `alchemy`, on the umbrella `mix.exs`:

```elixir
releases: [
  alchemy: [
    applications: [
      alchemy_runtime: :permanent,
      alchemy_core: :permanent
    ]
  ]
]
```

`mix release` at the umbrella root must build `_build/prod/rel/alchemy/bin/alchemy`. `alchemy_runtime` depends on `{:alchemy_core, in_umbrella: true}` with the default `runtime: true`, so core starts before runtime. Both show up in `Application.started_applications/0` after the release boots.

Rejected: `runtime: false` plus `Application.ensure_all_started/1` from inside runtime's `start/2`. Config is already loaded before either application starts, so the empty plugin list is visible to core without a manual start sequence, and a nested ensure-all-started call can deadlock the application controller.

### Plugin list

Committed config sets an explicit empty list:

```elixir
config :alchemy_runtime, :plugins, []
```

`AlchemyRuntime.plugins/0` returns `Application.get_env(:alchemy_runtime, :plugins, [])`. A missing key and `[]` are the same supported state: infrastructure only. `AlchemyCore.PluginSupervisor` reads that key while it starts. It starts no children when the list is empty. A non-empty list raises before it starts any worker, with a message that plugin loading is issue #2, so the TCP listener child is never started. No manifest, no module scan, no implicit workers.

Core may read the `:alchemy_runtime` config key. That is configuration, not a Mix dependency. `apps/alchemy_core/mix.exs` depends only on `{:ecto_sql, "~> 3.15"}` and `{:postgrex, "~> 0.23"}` (Hex releases checked 2026-12-04; `ecto_sql` 3.15 accepts `postgrex ~> 0.19 or ~> 1.0`). The compiled `.app` applications list must not include `:alchemy_runtime`, `:alchemy_web`, `:phoenix`, `:thousand_island`, or any app whose name starts with `alchemy_protocol_`.

Rejected: core calling `AlchemyRuntime.plugins/0`. That would make the core application compile against the composition app.

### Supervision order

`AlchemyCore.Application` starts a `:one_for_one` supervisor named `AlchemyCore.Supervisor`. Child ids, in start order:

1. `AlchemyCore.Config` — GenServer placeholder
2. `AlchemyCore.Registries` — Supervisor; starts one `Registry` named `AlchemyCore.Registry` (`keys: :unique`)
3. `Alchemy.Repo` — the only real worker (Ecto)
4. `AlchemyCore.Notifier` — GenServer placeholder (#4)
5. `AlchemyCore.EventBus` — GenServer placeholder (#30)
6. `AlchemyCore.TickScheduler` — GenServer placeholder (#31)
7. `AlchemyCore.EntitySupervisor` — Supervisor placeholder, no children (#32)
8. `AlchemyCore.PluginSupervisor` — Supervisor; empty when the plugin list is empty
9. `AlchemyCore.ConnectionSupervisor` — Supervisor placeholder, no children (#3)
10. `AlchemyCore.TcpListener` — GenServer placeholder; `init` raises unless `Process.whereis(AlchemyCore.PluginSupervisor)` is already set; it does not open a socket

On OTP 29.1.3, `Supervisor.which_children/1` returns this start order. Verified in stdlib `supervisor.erl`: child ids are stored newest-first and `children_to_list/4` reverses them. The release smoke test asserts `which_children` ids equal this list. Placeholders are permanent, do nothing else, and name the later issue in a one-line moduledoc.

`AlchemyRuntime.Supervisor` has no children.

Rejected: one combined "config/registries" process and one combined "repo and notifier" process. The acceptance text groups those stages; separate children keep later issues (#2, #3, #4, #30, #31, #32) able to replace one placeholder without reordering the rest.

### Shared repo and migrations

`Alchemy.Repo` lives in `alchemy_core` and is the single shared repo plugins will use (`use Ecto.Repo, otp_app: :alchemy_core, adapter: Ecto.Adapters.Postgres`). Define it in `apps/alchemy_core/lib/alchemy/repo.ex`. Core migrations live at `apps/alchemy_core/priv/repo/migrations` (commit the directory with `.gitkeep`; do not add a domain migration). Ecto's default lookup is `priv/<priv>/migrations` with `:priv` defaulting to `"repo"`, which is that directory.

Do not set `:priv`, do not call `Ecto.Migrator` during boot, and do not pass an explicit path list to `Ecto.Migrator.run/4` or a release command. Issue #33 (blocked by #29 and #2) adds per-plugin migration paths, a release `migrate` task, and an ordered migrator. A hard-coded path in this skeleton would block that. The extension point is the unset `:priv` plus the default directory, so a later migrator can append plugin paths without renaming the repo or moving core's directory.

`repo_config_test.exs` (S4) asserts the module is `Alchemy.Repo`, `otp_app` is `:alchemy_core`, the application that loads it is `:alchemy_core`, `Ecto.Migrator.migrations_path/1` is `apps/alchemy_core/priv/repo/migrations`, and repo config has no `:priv` override.

Rejected: `AlchemyCore.Repo`. The owner named the shared module `Alchemy.Repo` so later plugins have one stable name.

### Database configuration

All connection settings are in `config/runtime.exs`, which Mix and the release load automatically. No port default anywhere: not in `runtime.exs`, `config.exs`, app env, release `env.sh`, compose defaults, or shell `${DB_PORT:-...}`.

- `DB_PORT` unset or empty raises `DB_PORT is required and has no default`.
- `DB_PORT` that is not an integer from 1 to 65535 raises `DB_PORT must be an integer`.
- `DB_HOST` unset means `127.0.0.1`. `localhost`, `127.0.0.1`, and an absolute unix-socket path are local. Anything else raises `refusing non-local database host`.
- A socket path does not waive `DB_PORT`.
- Username and password come from `POSTGRES_USER` and `POSTGRES_PASSWORD`. When unset, the app and `bin/setup` use the throwaway local values `postgres` and `postgres`. Do not commit another secret.
- Database name: `POSTGRES_DB` when set; otherwise `alchemy_test` for `MIX_ENV=test` and `alchemy_dev` otherwise.

`config/runtime.exs` reads the process environment only. It does not read `.env.worktree`. Reading that file would hide an unset `DB_PORT` and break S5. Test helpers may load `.env.worktree` when `DB_PORT` is unset so `mix test` sees the worktree port; the S5 subprocess must run with `DB_PORT` removed and must not load the file.

The container's own listen port in `compose.yaml` is the image port 5432 on the right-hand side of the mapping. The published side is `127.0.0.1:${DB_PORT:?DB_PORT is required and has no default}:5432` with no default. That line is the only allowed `5432` under `config/`, `apps/`, `bin/`, and `compose.yaml`.

### Setup command

`bin/setup` is the single committed setup command. It is idempotent and executable.

1. From the repo root, load `.env.worktree` when `DB_PORT` is not already set.
2. Exit 1 with `DB_PORT is required and has no default` when `DB_PORT` is still unset.
3. Exit 1 with `refusing non-local database host` when `DB_HOST` is set to anything other than `localhost`, `127.0.0.1`, or an absolute socket path. When `DB_HOST` is a socket path, exit 1 with `bin/setup starts TCP Postgres on 127.0.0.1 only` (the host is local, and this task does not provision a socket).
4. Exit 1 with `refusing non-local docker host` when `DOCKER_HOST` is set to a non-local value.
5. Export the throwaway `POSTGRES_USER` / `POSTGRES_PASSWORD` defaults, then `docker compose -f compose.yaml up -d --wait`. Compose project and volume names include `DB_PORT` so worktrees do not share a container.
6. Using host `psql` against `127.0.0.1:$DB_PORT`, create `alchemy_dev` and `alchemy_test` if they are missing.
7. A second run leaves the container and databases in place and exits 0.

Do not add `workflow.setup_command` to `.maestro/config.yml` in this task. Do not edit `AGENTS.md` or `qa-plan.md`.

### Tests

Task 1 writes the tests and the smallest umbrella that lets `mix test` compile and run. That scaffold is an empty core supervisor and an empty runtime supervisor, with no Ecto dependency, no release, and no `bin/setup`. Scenario tests use assertions, so a missing module or missing script is a failed assertion. After Task 1 the suite is red. Do not weaken those tests.

`test/test_helper.exs` in each app may load `DB_PORT` from `.env.worktree` when the variable is unset. S5 starts a subprocess with `DB_PORT` stripped.

S6 is a negative test. It is green once the scaffold compiles with no forbidden dependency, and it must stay green when Task 3 adds Ecto. The rest of the suite stays red until the task that implements that scenario.

`mix test` after Task 4 is the acceptance command. Run it from the umbrella root with Postgres up and `DB_PORT` available: `bin/setup`, then `mix deps.get && mix test`. Intermediate tasks run the test files they turn green. Task 3 leaves the release smoke red. Task 4 turns S1, S2, and S3 green.

Release smoke (S2 and S3) is an ExUnit test, not a hand-run script. It runs `MIX_ENV=prod mix release --overwrite` from the umbrella root, then `_build/prod/rel/alchemy/bin/alchemy eval` with `DB_PORT` in that process's environment. The eval prints started application names, `Supervisor.which_children(AlchemyCore.Supervisor)` ids, `AlchemyRuntime.plugins()`, the plugin supervisor's child count, and that the listener did not open a socket. Give the test a module timeout of at least three minutes. Do not exclude it from the default `mix test`.

### Out of scope

Plugin manifests and validation (#2), event dispatch (#30), tick logic (#31), socket accept and Thousand Island (#3), queue tables and `LISTEN`/`NOTIFY` (#4), plugin migration discovery (#33), Phoenix (#1), protocol plugins (#5), and game rules. Placeholders occupy supervision slots only.

### Invariants

- No default for `DB_PORT`.
- `Alchemy.Repo` in `:alchemy_core` is the only repo, and its migrations path stays Ecto's default `priv/repo/migrations` with no `:priv` override and no boot-time migrator.
- Setup and the repo refuse non-local database hosts.
- Core's Mix and compiled application graph exclude `alchemy_web`, `alchemy_runtime`, protocol apps, and game plugins.
- An empty plugin list starts no plugin workers.
- The listener placeholder starts only after `AlchemyCore.PluginSupervisor` is registered, and it binds no port.
- No credentials beyond the throwaway `postgres` / `postgres` local defaults, applied through the environment.

## Waves

Wave 1 writes the red suite and the host umbrella. Wave 2 adds setup. Wave 3 makes core, the repo, and the dependency boundary real. Wave 4 makes the release and the empty plugin list real. One task per wave, in order.

### Task 1. Write failing scenario tests
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** mix.exs, .formatter.exs, .gitignore, README.md, config/config.exs, apps/alchemy_core/mix.exs, apps/alchemy_core/lib/alchemy_core/application.ex, apps/alchemy_core/test/test_helper.exs, apps/alchemy_core/test/repo_config_test.exs, apps/alchemy_core/test/dependency_graph_test.exs, apps/alchemy_core/test/supervision_order_test.exs, apps/alchemy_core/test/setup_command_test.exs, apps/alchemy_runtime/mix.exs, apps/alchemy_runtime/lib/alchemy_runtime/application.ex, apps/alchemy_runtime/test/test_helper.exs, apps/alchemy_runtime/test/plugin_list_test.exs, apps/alchemy_runtime/test/release_smoke_test.exs
**Covers:** S1, S2, S3, S4, S5, S6

Create the umbrella with `mix new` (Elixir `~> 1.20`) and one `--sup` app each for `alchemy_core` and `alchemy_runtime`. This is host scaffolding so the tests compile. Drop generated `hello` modules and their tests. Core's `mix.exs` has no Hex deps yet. Runtime's only dep is `{:alchemy_core, in_umbrella: true}`. Both application supervisors start with an empty child list. Root `mix.exs` has no release and no setup alias. `config/config.exs` sets no port and no plugin key yet. `.gitignore` is the Mix one (`/_build/`, `/deps/`, `/cover/`, `/tmp/`, `erl_crash.dump`, `*.ez`). README names `bin/setup`, the `DB_PORT` rule, `mix deps.get && mix test`, and `mix release`.

Write these tests, asserting the contracts in Global constraints, so they fail on the scaffold:

- `repo_config_test.exs` (S4, S5): `Alchemy.Repo` is loaded from `:alchemy_core` with `otp_app: :alchemy_core`; `Ecto.Migrator.migrations_path/1` is `apps/alchemy_core/priv/repo/migrations` and config has no `:priv` override; with `DB_PORT` set to the worktree port, the repo's configured port equals that integer and `SELECT inet_server_port()` returns it; a source scan rejects a `DB_PORT` default, any `5432` outside the one compose mapping, and any explicit `Ecto.Migrator` path; a subprocess with `DB_PORT` unset exits non-zero and prints `DB_PORT is required and has no default`.
- `dependency_graph_test.exs` (S6): load the compiled `alchemy_core.app` and Mix deps and reject `alchemy_web`, `alchemy_runtime`, `phoenix`, `thousand_island`, and names starting with `alchemy_protocol_`.
- `supervision_order_test.exs` (S2 child order, in process): `Supervisor.which_children(AlchemyCore.Supervisor)` ids equal the ten-module list.
- `setup_command_test.exs` (setup half of S4 and S5): `bin/setup` exits 1 with `DB_PORT is required and has no default` when the variable is unset, and exits 1 with `refusing non-local database host` for a host such as `db.example.com`. Missing script is a failed assertion.
- `plugin_list_test.exs` (S3): `AlchemyRuntime.plugins()` returns `[]`, `AlchemyRuntime.Supervisor` has no children, and `AlchemyCore.PluginSupervisor` has no children.
- `release_smoke_test.exs` (S2, S3): build the `alchemy` release and eval the running system, as specified under Tests.

S1 is this suite: both apps contain these tests, and `mix test` at the root is the command that must eventually exit 0. After this task it exits non-zero. S6 may already pass.

### Task 2. Add the local Postgres setup command
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** bin/setup, compose.yaml
**Covers:** S1, S4, S5

Add `compose.yaml` and executable `bin/setup` exactly as specified under Setup command and Database configuration. Published port binds `127.0.0.1` and uses `${DB_PORT:?DB_PORT is required and has no default}` with the container port `5432` on the right-hand side only. Image: `postgres:17-alpine`. No password and no port default in the compose file; the script exports the throwaway role before it runs compose.

`setup_command_test.exs` goes green, including a second run that exits 0 while the container is already up. Do not change Task 1 assertions. Repo boot tests stay red until Task 3. The release smoke stays red until Task 4.

### Task 3. Implement core supervision, repo, and dependency boundary
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2
**Files:** apps/alchemy_core/mix.exs, apps/alchemy_core/lib/alchemy_core/application.ex, apps/alchemy_core/lib/alchemy/repo.ex, apps/alchemy_core/lib/alchemy_core/config.ex, apps/alchemy_core/lib/alchemy_core/registries.ex, apps/alchemy_core/lib/alchemy_core/notifier.ex, apps/alchemy_core/lib/alchemy_core/event_bus.ex, apps/alchemy_core/lib/alchemy_core/tick_scheduler.ex, apps/alchemy_core/lib/alchemy_core/entity_supervisor.ex, apps/alchemy_core/lib/alchemy_core/plugin_supervisor.ex, apps/alchemy_core/lib/alchemy_core/connection_supervisor.ex, apps/alchemy_core/lib/alchemy_core/tcp_listener.ex, apps/alchemy_core/priv/repo/migrations/.gitkeep, config/config.exs, config/runtime.exs
**Covers:** S2, S4, S5, S6

Add the Ecto deps to `alchemy_core` only. Implement `config/runtime.exs`, `Alchemy.Repo`, the ten children, and the top-level supervisor in the order and with the failure strings under Global constraints. Set `config :alchemy_core, ecto_repos: [Alchemy.Repo]` and `config :alchemy_runtime, :plugins, []` in `config/config.exs`. Leave `:priv` unset so `priv/repo/migrations` stays the default directory #33 can extend.

Run `bin/setup` first. `repo_config_test.exs`, `supervision_order_test.exs`, and `dependency_graph_test.exs` pass, including a real connection on the worktree `DB_PORT` and the unset-`DB_PORT` subprocess. `PluginSupervisor` still treats a non-empty list as a startup error that names issue #2. Placeholders do not subscribe, tick, accept, or create tables.

Leave the release smoke red. Do not add the release in this task.

### Task 4. Compose the runtime release and empty plugin list
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 1, 2, 3
**Files:** mix.exs, apps/alchemy_runtime/lib/alchemy_runtime.ex
**Covers:** S1, S2, S3

Add `AlchemyRuntime.plugins/0` and the umbrella release `alchemy` from Release composition. Keep `AlchemyRuntime.Supervisor` empty. Do not add runtime deps beyond `alchemy_core`.

`plugin_list_test.exs` and `release_smoke_test.exs` pass: the eval shows `:alchemy_core` and `:alchemy_runtime` started, the ten core children in order, `plugins == []`, no plugin children, and the listener not listening. From a clean environment with `bin/setup` and `DB_PORT` exported, `mix deps.get && mix test` at the umbrella root exits 0, with at least one passing test in each app (S1).
