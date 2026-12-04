# Plan: Core umbrella and runtime composition skeleton
**Status:** Approved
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

On this machine (Elixir 1.20.5, OTP 29), a three-child `:one_for_one` supervisor returned `Supervisor.which_children/1` ids `[3, 2, 1]` (newest first). `:supervisor.which_children/1` returned the same list. Tests assert start order by reversing that list: `Enum.reverse(ids)` equals the list above. Do not compare `which_children` to the start list directly. Placeholders are permanent, do nothing else, and name the later issue in a one-line moduledoc.

`AlchemyRuntime.Supervisor` has no children.

Rejected: one combined "config/registries" process and one combined "repo and notifier" process. The acceptance text groups those stages; separate children keep later issues (#2, #3, #4, #30, #31, #32) able to replace one placeholder without reordering the rest.

### Shared repo and migrations

`Alchemy.Repo` lives in `alchemy_core` and is the single shared repo plugins will use (`use Ecto.Repo, otp_app: :alchemy_core, adapter: Ecto.Adapters.Postgres`). Define it in `apps/alchemy_core/lib/alchemy/repo.ex`. Core migrations live at `apps/alchemy_core/priv/repo/migrations` (commit the directory with `.gitkeep`; do not add a domain migration). Ecto's default priv directory is the repo module's last segment, lowercased (`Repo` → `priv/repo`). Leaving `:priv` unset is what selects that directory.

`Ecto.Migrator.migrations_path/1` returns `Application.app_dir(:alchemy_core, "priv/repo/migrations")`. That path is under `_build` (a symlink in dev and test), not the source tree. `repo_config_test.exs` (S4) asserts the module is `Alchemy.Repo`, `otp_app` is `:alchemy_core`, the application that loads it is `:alchemy_core`, `migrations_path/1` equals that `app_dir` path, repo config has no `:priv` key, and the source directory `apps/alchemy_core/priv/repo/migrations` exists in the tree.

Do not set `:priv`, do not call `Ecto.Migrator` during boot, and do not pass an explicit path list to `Ecto.Migrator.run/4` or a release command. Issue #33 (blocked by #29 and #2) adds per-plugin migration paths, a release `migrate` task, and an ordered migrator. A hard-coded path in this skeleton would block that. The extension point is the unset `:priv` plus the default `priv/repo` directory, so a later migrator can append plugin paths without renaming the repo or moving core's directory.

Rejected: `AlchemyCore.Repo`. The owner named the shared module `Alchemy.Repo` so later plugins have one stable name.

### Database configuration

All connection settings are in `config/runtime.exs`, which Mix and the release load automatically. No port default anywhere: not in `runtime.exs`, `config.exs`, app env, release `env.sh`, compose defaults, or shell `${DB_PORT:-...}`.

- `DB_PORT` unset or empty raises `DB_PORT is required and has no default`.
- `DB_PORT` that is not an integer from 1 to 65535 raises `DB_PORT must be an integer`.
- `DB_HOST` unset means `127.0.0.1`. `localhost`, `127.0.0.1`, and an absolute unix-socket path are local. Anything else raises `refusing non-local database host`.
- A socket path does not waive `DB_PORT`. When `DB_HOST` is an absolute path, pass it to Postgrex as `socket_dir` and still pass `port` from `DB_PORT` (Postgrex puts that port in the socket filename). Do not set `hostname` in that case. When `DB_HOST` is `localhost` or `127.0.0.1`, set `hostname` and `port` and do not set `socket_dir`.
- Username and password come from `POSTGRES_USER` and `POSTGRES_PASSWORD`. When unset, the app and `bin/setup` use the throwaway local values `postgres` and `postgres`. Do not commit another secret.
- Database name comes from `config_env()`: `POSTGRES_DB` when set; otherwise `alchemy_test` when `config_env()` is `:test`, and `alchemy_dev` for every other env. A release boots with `config_env() == :prod`, so it uses `alchemy_dev`. `bin/setup` creates `alchemy_dev` (and `alchemy_test`) so the release smoke can connect.

`config/runtime.exs` reads the process environment only. It does not read `.env.worktree`. Mix evaluates `config/runtime.exs` before `test/test_helper.exs`, so a helper cannot supply a missing `DB_PORT`. The shell exports it before `mix test`. The S5 subprocess runs with `DB_PORT` removed and does not source `.env.worktree`.

The container's own listen port in `compose.yaml` is the image port 5432 on the right-hand side of the mapping. The published side is `127.0.0.1:${DB_PORT:?DB_PORT is required and has no default}:5432` with no default. That line is the only allowed `5432` under `config/`, `apps/`, `bin/`, and `compose.yaml`.

### Setup command

`bin/setup` is the single committed setup command. It is idempotent and executable.

1. Env file path is `$ALCHEMY_ENV_FILE`, default `<repo root>/.env.worktree`. If that path exists, source it without overriding variables already set. If it does not exist, skip it. The unset-`DB_PORT` test points `ALCHEMY_ENV_FILE` at a nonexistent file so the real `.env.worktree` is not loaded.
2. Exit 1 with `DB_PORT is required and has no default` when `DB_PORT` is still unset.
3. Exit 1 with `refusing non-local database host` when `DB_HOST` is set to anything other than `localhost`, `127.0.0.1`, or an absolute socket path. When `DB_HOST` is a socket path, exit 1 with `bin/setup starts TCP Postgres on 127.0.0.1 only` (the host is local, and this task does not provision a socket).
4. Exit 1 with `refusing non-local docker host` when `DOCKER_HOST` is set and is not a `unix://` socket. Then, before compose, require `docker context inspect --format '{{.Endpoints.docker.Host}}'` to print a `unix://` endpoint (on this machine the local value is `unix:///var/run/docker.sock`). Any other effective endpoint gets the same refusal.
5. Export the throwaway `POSTGRES_USER` / `POSTGRES_PASSWORD` defaults, then `docker compose -f compose.yaml up -d --wait`. Compose project and volume names include `DB_PORT` so worktrees do not share a container.
6. Using host `psql` against `127.0.0.1:$DB_PORT`, create `alchemy_dev` and `alchemy_test` if they are missing. The release connects to `alchemy_dev`.
7. A second run leaves the container and databases in place and exits 0.

Do not add `workflow.setup_command` to `.maestro/config.yml` in this task. Do not edit `AGENTS.md` or `qa-plan.md`.

### Tests

Task 1 writes the tests and the smallest umbrella that lets `mix test` compile and run. That scaffold is an empty core supervisor and an empty runtime supervisor, with no Ecto dependency, no release, and no `bin/setup`. Scenario tests use assertions, so a missing module or missing script is a failed assertion. After Task 1 the suite is red. Do not weaken those tests.

`test/test_helper.exs` only starts ExUnit. It does not read `.env.worktree`. S5 starts a subprocess with `DB_PORT` removed from its environment.

S6 is a negative test. It is green once the scaffold compiles with no forbidden dependency, and it must stay green when Task 3 adds Ecto. The rest of the suite stays red until the task that implements that scenario.

Acceptance command, from the umbrella root, after Postgres is up. The shell export is required because `mix test` will not load `.env.worktree`:

```bash
bin/setup
set -a; . ./.env.worktree; set +a
mix deps.get && mix test
```

Intermediate tasks run the test files they turn green. Task 3 leaves the release smoke red. Task 4 turns S1, S2, and S3 green.

S1 is verified from the per-app summaries `mix test` prints at the umbrella root (`==> alchemy_core` and `==> alchemy_runtime`, each with a test count). Both counts are at least 1 and the process exits 0. Do not add a meta-test that counts tests.

Release smoke (S2 and S3) is one non-async ExUnit test, not a hand-run script. `bin/alchemy eval` does not boot the system; do not use it.

- Build once, in `setup_all`, serially. The `mix test` process has `MIX_ENV=test`, so the build command's environment must set `MIX_ENV=prod` explicitly (`System.cmd` with that entry overriding the parent). The same environment includes `DB_PORT` and the Postgres role variables, because Mix loads `config/runtime.exs` while assembling the release.
- `@moduletag timeout: 300_000` covers `setup_all` and the test, including the prod build and the daemon start. Do not exclude the test from the default `mix test`.
- Start with `bin/alchemy daemon`, passing `DB_PORT` (and the Postgres role variables) in that process's environment so the booted `runtime.exs` sees them. Poll `bin/alchemy pid` until it exits 0, with a bounded timeout inside the test budget. Then query with `bin/alchemy rpc "<expr>"`.
- The rpc expression runs on the booted node. It returns started application names, `Enum.reverse` of `Supervisor.which_children(AlchemyCore.Supervisor)` ids, `AlchemyRuntime.plugins()`, the plugin supervisor's child count, and that the listener did not open a socket.
- `on_exit` always runs `bin/alchemy stop`, including when start or rpc fails.

### Out of scope

Plugin manifests and validation (#2), event dispatch (#30), tick logic (#31), socket accept and Thousand Island (#3), queue tables and `LISTEN`/`NOTIFY` (#4), plugin migration discovery (#33), Phoenix (#1), protocol plugins (#5), and game rules. Placeholders occupy supervision slots only.

### Invariants

- No default for `DB_PORT`.
- `Alchemy.Repo` in `:alchemy_core` is the only repo. `:priv` stays unset, so Ecto uses `priv/repo` from the module's last segment. `migrations_path/1` is the `app_dir` path; the committed source directory is `apps/alchemy_core/priv/repo/migrations`. No boot-time migrator.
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

Create the umbrella with `mix new` (Elixir `~> 1.20`) and one `--sup` app each for `alchemy_core` and `alchemy_runtime`. This is host scaffolding so the tests compile. Generate into a scratch directory and copy only new Mix files. Do not let `mix new` overwrite the tracked `.gitignore`, `AGENTS.md`, or `.maestro/`. Keep every existing `.gitignore` entry (including `.env.worktree`, `.maestro/signoff/*.local.json`, and `.maestro/maestro.db*`) and append `/tmp/` only if it is missing. Drop generated `hello` modules and their tests. Core's `mix.exs` has no Hex deps yet. Runtime's only dep is `{:alchemy_core, in_umbrella: true}`. Both application supervisors start with an empty child list. Root `mix.exs` has no release and no setup alias. `config/config.exs` sets no port and no plugin key yet. Each `test_helper.exs` only calls `ExUnit.start()`. README gives the acceptance command: `bin/setup`, then `set -a; . ./.env.worktree; set +a`, then `mix deps.get && mix test`, plus the `DB_PORT` rule and `mix release`.

Write these tests, asserting the contracts in Global constraints, so they fail on the scaffold:

- `repo_config_test.exs` (S4, S5): `Alchemy.Repo` is loaded from `:alchemy_core` with `otp_app: :alchemy_core`; `Ecto.Migrator.migrations_path/1` equals `Application.app_dir(:alchemy_core, "priv/repo/migrations")`; the source directory `apps/alchemy_core/priv/repo/migrations` exists and repo config has no `:priv` key; with `DB_PORT` set to the worktree port, `Alchemy.Repo.config()[:port]` equals that integer and `Alchemy.Repo.query!("SELECT 1")` succeeds (do not use `inet_server_port/0`; it returns the container's internal 5432); a source scan rejects a `DB_PORT` default, any `5432` outside the one compose mapping, and any explicit `Ecto.Migrator` path; a subprocess with `DB_PORT` removed exits non-zero and prints `DB_PORT is required and has no default`.
- `dependency_graph_test.exs` (S6): load the compiled `alchemy_core.app` and Mix deps and reject `alchemy_web`, `alchemy_runtime`, `phoenix`, `thousand_island`, and names starting with `alchemy_protocol_`.
- `supervision_order_test.exs` (S2 child order, in process): `Enum.reverse` of `Supervisor.which_children(AlchemyCore.Supervisor)` ids equals the ten-module start list.
- `setup_command_test.exs` (setup half of S4 and S5): with `ALCHEMY_ENV_FILE` pointed at a nonexistent file and `DB_PORT` unset, `bin/setup` exits 1 and prints `DB_PORT is required and has no default`; with that missing env file, `DB_PORT` set, and `DB_HOST=db.example.com`, it exits 1 and prints `refusing non-local database host`; with that missing env file, `DB_PORT` set, and `DOCKER_HOST=tcp://203.0.113.1:2375`, it exits 1 and prints `refusing non-local docker host`; a second `bin/setup` run, using the default env file, exits 0. Missing script is a failed assertion.
- `plugin_list_test.exs` (S3): `AlchemyRuntime.plugins()` returns `[]`, `AlchemyRuntime.Supervisor` has no children, and `AlchemyCore.PluginSupervisor` has no children.
- `release_smoke_test.exs` (S2, S3): boot the `alchemy` release with `daemon`, `pid`, `rpc`, and `stop`, as specified under Tests.

S1's mechanical check is the umbrella `mix test` per-app summary: `==> alchemy_core` and `==> alchemy_runtime` each show at least one test, and the command exits 0. After this task it exits non-zero. S6 may already pass.

### Task 2. Add the local Postgres setup command
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** bin/setup, compose.yaml
**Covers:** S1, S4, S5

Add `compose.yaml` and executable `bin/setup` exactly as specified under Setup command and Database configuration. Published port binds `127.0.0.1` and uses `${DB_PORT:?DB_PORT is required and has no default}` with the container port `5432` on the right-hand side only. Image: `postgres:17-alpine`. No password and no port default in the compose file; the script exports the throwaway role before it runs compose. Honor `ALCHEMY_ENV_FILE`, and refuse a non-local `DOCKER_HOST` or a non-`unix://` endpoint from `docker context inspect` before `compose up`. Create `alchemy_dev` and `alchemy_test`.

`setup_command_test.exs` goes green, including the second run that exits 0. Do not change Task 1 assertions. Repo boot tests stay red until Task 3. The release smoke stays red until Task 4.

### Task 3. Implement core supervision, repo, and dependency boundary
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2
**Files:** apps/alchemy_core/mix.exs, apps/alchemy_core/lib/alchemy_core/application.ex, apps/alchemy_core/lib/alchemy/repo.ex, apps/alchemy_core/lib/alchemy_core/config.ex, apps/alchemy_core/lib/alchemy_core/registries.ex, apps/alchemy_core/lib/alchemy_core/notifier.ex, apps/alchemy_core/lib/alchemy_core/event_bus.ex, apps/alchemy_core/lib/alchemy_core/tick_scheduler.ex, apps/alchemy_core/lib/alchemy_core/entity_supervisor.ex, apps/alchemy_core/lib/alchemy_core/plugin_supervisor.ex, apps/alchemy_core/lib/alchemy_core/connection_supervisor.ex, apps/alchemy_core/lib/alchemy_core/tcp_listener.ex, apps/alchemy_core/priv/repo/migrations/.gitkeep, config/config.exs, config/runtime.exs
**Covers:** S2, S4, S5, S6

Add the Ecto deps to `alchemy_core` only. Implement `config/runtime.exs`, `Alchemy.Repo`, the ten children, and the top-level supervisor in the order and with the failure strings under Global constraints. Set `config :alchemy_core, ecto_repos: [Alchemy.Repo]` and `config :alchemy_runtime, :plugins, []` in `config/config.exs`. Choose the database with `config_env()` (`:test` → `alchemy_test`, otherwise `alchemy_dev`). Leave `:priv` unset so the default priv segment stays `repo`. Map a socket-path `DB_HOST` to Postgrex `socket_dir`.

Run `bin/setup`, then export `.env.worktree`, before the repo tests. `repo_config_test.exs`, `supervision_order_test.exs`, and `dependency_graph_test.exs` pass: configured `:port` equals `DB_PORT`, `SELECT 1` succeeds, `migrations_path/1` equals the `app_dir` path, and the reversed child ids match the start list. `PluginSupervisor` still treats a non-empty list as a startup error that names issue #2. Placeholders do not subscribe, tick, accept, or create tables.

Leave the release smoke red. Do not add the release in this task.

### Task 4. Compose the runtime release and empty plugin list
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 1, 2, 3
**Files:** mix.exs, apps/alchemy_runtime/lib/alchemy_runtime.ex
**Covers:** S1, S2, S3

Add `AlchemyRuntime.plugins/0` and the umbrella release `alchemy` from Release composition. Keep `AlchemyRuntime.Supervisor` empty. Do not add runtime deps beyond `alchemy_core`.

`plugin_list_test.exs` and `release_smoke_test.exs` pass. The rpc result shows `:alchemy_core` and `:alchemy_runtime` started, the reversed child ids equal to the ten-module start list, `plugins == []`, no plugin children, and the listener not listening. The daemon was started with `DB_PORT` set and connects to `alchemy_dev`. `on_exit` stops it. After `bin/setup` and `set -a; . ./.env.worktree; set +a`, `mix deps.get && mix test` at the umbrella root exits 0, and the printed `==> alchemy_core` and `==> alchemy_runtime` summaries each show at least one test (S1).
