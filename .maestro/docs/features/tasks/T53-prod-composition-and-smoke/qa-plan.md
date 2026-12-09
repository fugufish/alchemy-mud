# QA Plan: Prod composition and smoke
**Status:** Draft
**Task:** T53 Prod composition and smoke (#53)
**PRD:** GitHub issue #53@04ad524

## Scenarios

| Id | Scenario | Source | Mode | User-facing | Test |
|---|---|---|---|---|---|
| S1 | With `ALCHEMY_PLUGINS=alchemy_web` set in the OS environment (restore in `on_exit`), call `Config.Reader.read!("config/runtime.exs", env: :test)`. Expected: the returned config has no `:alchemy_runtime, :plugins` entry (runtime.exs does not act on `ALCHEMY_PLUGINS` outside `config_env() == :prod`), so the committed `config/test.exs` value is left to stand undisturbed. | AC1 | automated | n | `apps/alchemy_runtime/test/runtime_plugins_config_test.exs` (new) — mirror T54's `Config.Reader.read!/2` isolated-file-eval technique; set/clear `ALCHEMY_PLUGINS` with `System.put_env/2`/`delete_env/1` and restore its prior value (or absence) in `on_exit`. |
| S2 | With no OS-level `ALCHEMY_PLUGINS` override and the committed `config/test.exs`, run the ordinary `mix test` suite boot. Expected: `AlchemyRuntime.plugins() == []`, `AlchemyCore.PluginSupervisor` has no children, and `AlchemyRuntime.Supervisor` has no children. | AC2 | automated | n | `apps/alchemy_runtime/test/plugin_list_test.exs` — existing `AlchemyRuntime.PluginListTest`; rerun unmodified and confirm it still passes. |
| S3 | Call `Config.Reader.read!("config/runtime.exs", env: :prod)` twice: once with `ALCHEMY_PLUGINS` deleted from the OS env, once with it set to `""` (restore after each). Expected: both reads produce `config :alchemy_runtime, :plugins, []` — an explicit empty list, not the compiled `config/config.exs` default. | AC3 | automated | n | `apps/alchemy_runtime/test/runtime_plugins_config_test.exs` — table-driven case over `nil` and `""`, same isolated-eval technique as S1. |
| S4 | Call `Config.Reader.read!("config/runtime.exs", env: :prod)` with `ALCHEMY_PLUGINS="alchemy_web"`, then again with `ALCHEMY_PLUGINS="alchemy_web,alchemy_mccp"`. Expected: the first yields `[:alchemy_web]`; the second yields `[:alchemy_web, :alchemy_mccp]`, preserving the comma-separated order. | AC4 | automated | n | `apps/alchemy_runtime/test/runtime_plugins_config_test.exs` — table-driven case over a single-entry and a multi-entry value, same isolated-eval technique as S1/S3. |
| S5 | Call `Config.Reader.read!("config/runtime.exs", env: :prod)` with `ALCHEMY_PLUGINS="alchemy_web,,alchemy_mccp"` (a blank middle segment) and separately with a trailing blank (`"alchemy_web,"`). Expected: both raise, and the raised error's message contains the literal string `ALCHEMY_PLUGINS`. | AC5 | automated | n | `apps/alchemy_runtime/test/runtime_plugins_config_test.exs` — `assert_raise` wrapping each case, asserting on the exception message, same isolated-eval technique as S1. |
| S6 | Build a prod release with `DB_PORT`, `MUD_PORT`, `WEB_PORT` read from `.env.worktree` and `ALCHEMY_PLUGINS=alchemy_web` in its boot environment, start it as a daemon, then: issue `GET /health` against `WEB_BIND` (default `127.0.0.1`) on `WEB_PORT`; open a raw TCP connection to `MUD_PORT`; and inspect the booted node over `rpc`. Expected: `/health` returns HTTP 200 with JSON body `{"status":"ok"}`; the TCP connect to `MUD_PORT` succeeds; `Alchemy.Repo.config()[:port] == DB_PORT`; and the core supervision child-id order (`AlchemyCore.Supervisor`'s children) is unchanged from the committed `@start_order` list. | AC6 | automated | n | `apps/alchemy_runtime/test/release_smoke_test.exs` — extend the existing `ReleaseSmokeTest`: add `ALCHEMY_PLUGINS=alchemy_web` to the daemon's boot `env`, add an HTTP GET (via `:httpc`, already available on the booted node through `rpc`) against `WEB_PORT`/`/health` to the `@inspect_expr` result, and keep the existing `@start_order` and `DB_PORT`/`MUD_PORT` assertions. |
| S7 | In the same S6 smoke run's `rpc`-captured result, inspect `AlchemyRuntime.plugins()` and the running `AlchemyCore.PluginSupervisor` children. Expected: `result.plugins == [:alchemy_web]` and the plugin supervisor has a running child for `{:plugin, :alchemy_web}` (`result.plugin_children >= 1`, up from the current hardcoded `0`). | AC7 | automated | n | `apps/alchemy_runtime/test/release_smoke_test.exs` — same extended `@inspect_expr`/test as S6; add `result.plugins == [:alchemy_web]` and a non-zero `plugin_children` (or an explicit `{:plugin, :alchemy_web}` child-id membership check) assertion. |
| S8 | Scan `config/runtime.exs` and `apps/alchemy_runtime/test/release_smoke_test.exs` for a hardcoded numeric literal assigned as a fallback for `WEB_PORT`, `MUD_PORT`, or `DB_PORT` (e.g. `System.get_env("WEB_PORT", "4000")`, `|| 4000`, or a bare integer default in the `case`/`cond` port-parsing blocks). Expected: none found — every port value traces back to `System.get_env/1` (no second, default-supplying argument) with no numeric fallback branch. | AC8 | automated | n | `apps/alchemy_runtime/test/no_hardcoded_ports_test.exs` (new) — source-scan test over `config/runtime.exs` and `apps/alchemy_runtime/test/release_smoke_test.exs`, following the `SECRET_KEY_BASE` literal-scan pattern from T54's `secret_key_base_test.exs`. |
| S9 | Read `README.md`'s port/environment documentation. Expected: it documents `WEB_PORT` as required with no default and binding to port `0` under `MIX_ENV=test`, in the same style already used for `MUD_PORT`; and it adds an `ALCHEMY_PLUGINS` section (required/optional, accepted values, comma-separated-list and ordering behavior, prod-only scope) in that same style, placed near the `MUD_PORT`/`WEB_PORT`/Release sections. | AC9 | manual | n | N/A — manual read of `README.md`; nothing to automate about prose placement and wording. |

## Risk areas

- **`runtime.exs` evaluated in isolation (`Config.Reader.read!/2`) vs. the real release boot path.** S1, S3, S4, S5 exercise `config/runtime.exs` as a standalone file eval, which proves the file's own logic but does not exercise Mix's real config-merge order (`config.exs` → `MIX_ENV.exs` → `runtime.exs`) or a real release's config provider. S6/S7's real `mix release` + daemon boot is what actually proves the end-to-end prod composition story; keep both layers rather than relying on the isolated-eval tests alone.
- **Atom creation from untrusted `ALCHEMY_PLUGINS` input.** Turning comma-separated strings into atoms is a classic unbounded-atom-table risk if it uses `String.to_atom/1` instead of `String.to_existing_atom/1` (or a validated allowlist). Watch the implementation for this during review; `ALCHEMY_PLUGINS` is an operator-controlled release env var, not end-user input, but the atom table is still process-global and never garbage collected.
- **Port collisions across concurrent worktrees.** S6/S7's release smoke test binds real OS ports for `WEB_PORT`/`MUD_PORT`/`DB_PORT`; always read these from `.env.worktree` (via the `maestro ports` command), never hardcode a value, or two worktrees' smoke runs can collide.
- **`ALCHEMY_PLUGINS` leaking across test runs.** S1/S3/S4/S5 mutate the OS-level `ALCHEMY_PLUGINS` env var for an in-process `Config.Reader.read!/2` call; each must restore the prior value (or absence) in `on_exit` so a later test, or a later `mix test` invocation in the same shell, doesn't inherit a stray value.
- **Release build time.** `mix release --overwrite` in S6/S7 runs with a 300s module timeout; this test is comparatively slow and should stay tagged so it can be excluded from a fast inner dev loop while still running in CI/QA.
- **Supervision order regression.** S6 pins the core supervision child-id order (`@start_order`) as a byte-for-byte list; if the web plugin introduces any new top-level child (rather than nesting entirely under the existing `AlchemyCore.PluginSupervisor`), this assertion must be deliberately updated, not silently left stale.

### Seed data and fixtures

None. No database rows beyond what `bin/setup`'s standard `alchemy_dev`/`alchemy_test` provisioning already creates; S6/S7's `SELECT 1` and repo-config checks touch no application tables.

### Accounts

None. `/health` is unauthenticated (per #54); no login flow is in scope for this task.

### Flags and config

`ALCHEMY_PLUGINS` (new, prod-only, comma-separated list of OTP application atoms, no default beyond an explicit empty list) and `WEB_PORT`/`WEB_BIND`/`MUD_PORT`/`DB_PORT` (existing, required, no numeric default) in `config/runtime.exs`. The committed `config/config.exs` and `config/test.exs` plugin-list defaults are not overridden by `ALCHEMY_PLUGINS` outside `MIX_ENV=prod`.

### Services

S6/S7 need Postgres reachable at `DB_PORT` (via `bin/setup`) and build a real `mix release`; get this worktree's `db`, `mud`, `web`, and `maestro` ports with the `maestro ports` CLI command and read `DB_PORT`/`MUD_PORT`/`WEB_PORT` from `.env.worktree` — never hardcode a port. No service needs to be started by hand for S1–S5, S8, S9.

### Stubs and reset

No external stubs needed. S1/S3/S4/S5 must restore `ALCHEMY_PLUGINS`'s prior OS-env value (or absence) in `on_exit`, even on assertion failure. S6/S7 must stop the booted release daemon in `on_exit` (`bin/alchemy stop`) even on failure, as the existing `ReleaseSmokeTest` already does.

### Setup command

Run `bin/setup` from the umbrella root. It is idempotent; these tests need the standard umbrella compile plus the database already required by the existing suite (no new external dependency).
