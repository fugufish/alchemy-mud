# Plan: Prod composition and smoke
**Status:** Approved
**Task:** T53 Prod composition and smoke (#53)
**PRD:** GitHub issue #53@04ad524
**User-visible:** no — release composition and operator docs only. Every scenario is an internal config, release, or README check. No UX sign-off, seed data, account, or stub is required.

## Global constraints

Sources: issue #53, read through the owner decision comment, and the approved `qa-plan.md` @ `37b0dc8` (S1–S13, citing AC1–AC9). There is no task PRD file, architecture file, brief, or UX document. The owner decision supersedes AC3's literal `"[]"`: when `ALCHEMY_PLUGINS` is unset or empty outside test, `runtime.exs` does not override `:plugins`, so the committed `[:alchemy_telnet]` in `config/config.exs` stays. The approved QA plan encodes that decision and is the acceptance contract.

Task 1 alone owns every test edit and covers all automated scenarios, S1–S12. S2's plugin-list test and `apps/alchemy_core/test/release_applications_test.exs` already exist and stay unmodified; they lock the committed test list and the build-time `sys.config`. S13 is a manual README read. Later tasks make the automated tests pass and write the README. Do not weaken a test to get a green run.

**Verified in this worktree at `37b0dc8` (product tree identical to `04ad524`).** These are code facts, not proposed changes.

- `config/runtime.exs` requires `DB_PORT`, `WEB_PORT`, and `MUD_PORT` via `System.get_env/1`, parses each as an integer in `1..65_535`, and has no numeric fallback. `WEB_BIND` defaults to `"127.0.0.1"`. Test HTTP and TCP listen on port `0`. The file does not read `ALCHEMY_PLUGINS` and does not configure `:alchemy_runtime, :plugins`.
- `config/config.exs` commits `config :alchemy_runtime, :plugins, [:alchemy_telnet]` and listener `connection: [protocol_handlers: [:telnet_baseline], handlers: [%{module: AlchemyTelnet.Handler, offer: [{:will, 3}, {:will, 0}]}]]`. `config/test.exs` replaces that plugin list with `[]` and replaces both handler lists with `[]`. `AlchemyRuntime.PluginListTest` asserts the booted test env is `{:ok, []}`, `AlchemyRuntime.plugins() == []`, and both `AlchemyRuntime.Supervisor` and `AlchemyCore.PluginSupervisor` have no children.
- `handlers` is a list of maps and `protocol_handlers` is a list of atoms. Elixir config replaces non-keyword lists. The test suite already boots because `config/test.exs` clears those two lists. The comment in `config/config.exs` about keyword deep-merge applies to `{Module, opts}` entries, which is not the shape committed today.
- `AlchemyCore.TcpListener.start_link/1` resolves each `protocol_handlers` key through `AlchemyCore.PluginRegistry`. A missing key returns `{:error, {:missing_protocol_handler, key}}` and the permanent listener child does not start. README states that clearing `:plugins` without clearing both handler fields leaves the listener unable to start.
- `AlchemyCore.PluginSupervisor` loads `Application.get_env(:alchemy_runtime, :plugins, [])` and starts one temporary `PluginWorkerSupervisor` per plugin that has child specs, with id `{:plugin, plugin_id}`. `AlchemyWeb.Manifest` id is `:alchemy_web` and its only child is `AlchemyWeb.Supervisor`. `:alchemy_telnet` contributes no worker, which is why the current smoke test sees `plugin_children == 0` while `plugins == [:alchemy_telnet]`.
- The root `alchemy` release (`mix.exs`, `releases/0`) lists `alchemy_runtime: :permanent`, `alchemy_core: :permanent`, `alchemy_web: :load`, `alchemy_telnet: :load`, and `alchemy_calendar: :load`. No umbrella app lists `:inets` in `extra_applications`. `release_applications_test.exs` reads build-time `sys.config` and expects `:plugins == [:alchemy_telnet]` plus the telnet handler offer. `mix release` in that test does not export ports, so `runtime.exs` is applied at boot, not baked into `sys.config`.
- `release_smoke_test.exs` builds the release once in `setup_all` with `DB_PORT`, `MUD_PORT`, and `WEB_PORT` from the environment and a fixed per-worktree `RELEASE_NODE` (`alchemy_smoke_<DB_PORT>`). It has one test, which daemon-boots `@bin`, polls `bin/alchemy pid`, stops the daemon in `on_exit`, and asserts `@start_order`, `plugins == [:alchemy_telnet]`, `plugin_children == 0`, a TCP connect to `MUD_PORT`, and `Alchemy.Repo.config()[:port]`. It does not set `ALCHEMY_PLUGINS` or request `/health`. `@moduletag timeout: 300_000` stays.
- `GET /health` already returns 200 `{"status":"ok"}` from `AlchemyWeb.Router` when the web plugin is running. `AlchemyWeb.Supervisor` starts `:phoenix_pubsub`, `:phoenix`, and `:bandit`, then PubSub and the endpoint. Leave the manifest, that supervisor, the router, and the endpoint unchanged.
- `bin/setup` is idempotent. It provisions local Postgres and the `alchemy_dev` / `alchemy_test` databases. No scenario adds rows, accounts, or stubs.

**Product and boundaries.** In every non-test environment (`config_env() != :test`, including `:dev` and `:prod`), `config/runtime.exs` reads `ALCHEMY_PLUGINS`. Unset and `""` write nothing: no `:plugins` and no listener `:connection` override, so the committed `[:alchemy_telnet]` and its telnet handler config stand. A non-empty value is a comma-separated list that becomes atoms in order and is written to `:alchemy_runtime, :plugins`. Blank segments raise, and the exception message contains `ALCHEMY_PLUGINS`. Under `:test`, `runtime.exs` does not write `:plugins`, so `config/test.exs` stays `[]`. When a set list omits `:alchemy_telnet`, the same block sets the listener `protocol_handlers` and `handlers` to `[]` so `MUD_PORT` can open. When the list includes `:alchemy_telnet`, leave the committed handler config alone. The smoke release boots with `ALCHEMY_PLUGINS=alchemy_web`, serves `/health`, accepts TCP on `MUD_PORT`, and keeps `@start_order`. A second boot of the same release without the variable reports `[:alchemy_telnet]`.

**Ports, atoms, and files that stay.** Read `DB_PORT`, `MUD_PORT`, and `WEB_PORT` from the environment (exported from `.env.worktree`). Request a missing assignment with `maestro ports`. No numeric default for those three variables in `config/runtime.exs` or `release_smoke_test.exs`. `WEB_BIND`'s `"127.0.0.1"` default stays. `String.to_atom/1` is allowed only for a shape-checked `ALCHEMY_PLUGINS` segment, as decided below; do not atomize raw env text. Leave `config/config.exs`, `config/test.exs`, `AlchemyWeb.Manifest`, `AlchemyWeb.Supervisor`, the health route, and `release_applications_test.exs` unchanged. The root `mix.exs` edit is the single `inets: :load` line in the `alchemy` release applications list.

**Setup and test baseline.** From the umbrella root, `bin/setup` then `set -a; . ./.env.worktree; set +a`. No seed data and no accounts. Restore `ALCHEMY_PLUGINS` in `on_exit` (previous value, or delete it when it was absent), including on failure. Every smoke boot stops its daemon before the test ends and again in `on_exit`. Run the new tests, then `mix test`, `MIX_ENV=test mix compile --warnings-as-errors`, and `mix format --check-formatted`. Before the PR, the controller dispatches QA on the cheapest cloud tier for one full-suite run. S13 is a manual README read, not a product sign-off.

### Decision: parse ALCHEMY_PLUGINS outside test only

Evaluate the block only when `config_env() != :test`. Use `config_env/0`, which is correct in a release. Otherwise split on `","`, trim each segment, keep order, and do not sort or uniq. In `:test`, omit the key entirely. `Config.Reader.read!/2` on `config/runtime.exs` alone must show no `:alchemy_runtime`/`:plugins` entry for S1.

Rejected: gating with `config_env() == :prod` only. S8 requires `:dev` to honor the variable. Also rejected: writing `:plugins` under `:test`, and editing the committed `[:alchemy_telnet]` or test `[]` lines. The boot override belongs in `runtime.exs`; `sys.config` stays the committed telnet list so `release_applications_test.exs` remains green.

### Decision: unset/empty: no override

When `System.get_env("ALCHEMY_PLUGINS")` is `nil` or `""`, the non-test block writes no `:alchemy_runtime, :plugins` and no `AlchemyCore.TcpListener` `:connection`. The merged boot config then keeps the committed `[:alchemy_telnet]` and its telnet handlers (S3 in isolation, S4 on a real release boot). Only the whole variable being empty counts; a value such as `" "` or `","` is parsed and its blank segment raises (S9).

Rejected: writing an explicit `[]` for unset or empty. That was AC3's literal text; the owner decision on #53 supersedes it, because since T57 the committed default is `[:alchemy_telnet]` and an explicit `[]` would silently drop baseline telnet from every dev and prod boot that does not set the variable. Also rejected: writing `[:alchemy_telnet]` back from `runtime.exs` when unset. It duplicates `config/config.exs`, drifts the moment the committed list changes, and fails S3's "no entry at all" assertion.

### Decision: String.to_atom is acceptable for a shape-checked operator segment

`ALCHEMY_PLUGINS` is operator environment read once at boot. It is not request input. After trim, `""` and any segment that does not match `^[a-z][a-z0-9_]*$` raise a `RuntimeError` whose message contains the literal `ALCHEMY_PLUGINS` (S9's blank middle segment and trailing comma, and any other malformed token). Call `String.to_atom/1` only on segments that match. `nil` and `""` for the whole variable create no atoms.

Rejected: `String.to_atom/1` on the raw, unbounded segment. A blank must raise, and an arbitrary string must not be interned. Also rejected: `String.to_existing_atom/1`. `runtime.exs` runs before plugin applications are loaded, so a legitimate name may not exist as an atom yet. The test VM often already has `:alchemy_web` and `:alchemy_mccp`, so `to_existing_atom` can pass S5 and then fail release boot. An allowlist of known apps would also reject a future plugin without a code change, which this env-based composition is meant to avoid.

### Decision: clear telnet listener keys when a set list omits :alchemy_telnet

In the same non-test block, only when `ALCHEMY_PLUGINS` parsed to a list and `:alchemy_telnet` is not in it, set `AlchemyCore.TcpListener` `connection: [protocol_handlers: [], handlers: []]`. Non-keyword lists replace, so this removes `:telnet_baseline` and the `AlchemyTelnet.Handler` map while leaving the existing `:port` config in place (S6). When the list includes `:alchemy_telnet`, do not set `:connection`; the committed handler config remains (S7). When the variable is unset or empty, nothing is written (S3). S10 boots `ALCHEMY_PLUGINS=alchemy_web`, so the clear runs and `MUD_PORT` accepts a raw TCP connection.

Rejected: leaving the committed handler keys in place for a list without telnet. `TcpListener` then fails with `{:missing_protocol_handler, :telnet_baseline}` and the permanent child never opens `MUD_PORT`, so S10 cannot pass. Also rejected: clearing whenever the variable is merely set; S7 fails. Also rejected: adding `:alchemy_telnet` to the S10 value. S11 requires the plugin list to be exactly `[:alchemy_web]`.

### Decision: probe /health with :httpc on the booted node

Add a separate `@health_expr` that the release node evaluates over `rpc`: start `:inets`, GET `http://{WEB_BIND|127.0.0.1}:{WEB_PORT}/health` with `:httpc.request/4`, and print `health_status` plus `health_body` as a binary after its own marker. Only the S10/S11 test runs it; the S4 boot has no web plugin. Add `inets: :load` to the `alchemy` release only (root `mix.exs`, one line), because no app depends on `:inets` today and `mix release` ships the application closure, not every OTP library. The expression starts `:inets`; production supervision does not. Extend `@inspect_expr` with `plugin_child_ids` so S11 can assert `{:plugin, :alchemy_web}` is a running child. Keep the TCP connect in the test process, using `String.to_integer/1` on the env port.

Rejected: calling `:httpc` from the test VM. The approved QA plan puts the probe on the booted node over `rpc`. Also rejected: folding the probe into the shared `@inspect_expr`, which would make the S4 boot fail on a missing web listener. Also rejected: a one-off `:gen_tcp` HTTP client, which would avoid the release edit but drop the prescribed client. Also rejected: adding `:inets` to `alchemy_plugin_fixture` or to a supervision tree.

### Decision: S4 is a second, sequential daemon boot of the same release

`release_smoke_test.exs` keeps one `setup_all` build. Both boots use the same `@bin`, the same `RELEASE_NODE`, and the same `MUD_PORT`, `WEB_PORT`, and `DB_PORT`, so they must never overlap. Extract a private helper `boot_and_inspect(env)` that: asserts no daemon answers `bin/alchemy pid` (poll until it fails, bounded by `@boot_timeout_ms`), starts `daemon`, polls `pid` and `AlchemyRuntime.Supervisor`, runs `@inspect_expr`, and returns the decoded result. A second helper `stop_and_wait(env)` runs `bin/alchemy stop` and polls until `pid` fails and a `:gen_tcp.connect` to `MUD_PORT` is refused. Each test registers `on_exit(fn -> stop_and_wait(env) end)` before booting and also calls `stop_and_wait/1` explicitly once its rpc calls are done. The module stays `async: false`; ExUnit runs one module's tests serially and runs `on_exit` before the next test, so the two boots are sequential in either seed order. The S4 test's env is the shared env with `{"ALCHEMY_PLUGINS", nil}`, which unsets an inherited value; the S10 test's env adds `{"ALCHEMY_PLUGINS", "alchemy_web"}`.

Rejected: a second `RELEASE_NODE` or second port set for S4. The worktree has one assigned `MUD_PORT` and `WEB_PORT`, and a second set would need new port assignments. Also rejected: a second `mix release` build, which doubles a slow build for no coverage gain. Also rejected: leaving S4 as only a documented note. A real boot is feasible with sequential stop/start and is the only check of the full config merge.

## Waves

Three waves. Task 1 is alone in wave 1 and owns every test edit. Wave 2 runs the runtime implementation and the README together: they are file-disjoint, both depend only on Task 1, and the README is specified here so it does not wait on the code. Wave 3 verifies both. `release_applications_test.exs` and `plugin_list_test.exs` stay unmodified.

### Task 1. Write the failing tests for S1–S12
**Role:** qa
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_runtime/test/runtime_plugins_config_test.exs, apps/alchemy_runtime/test/no_hardcoded_ports_test.exs, apps/alchemy_runtime/test/release_smoke_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12

Write the tests against the final contract. Use `async: false` wherever the process env changes. Do not embed port numbers. Require `DB_PORT`, `MUD_PORT`, and `WEB_PORT` from the environment with the existing "export … before mix test" messages, and do not delete them. Capture the prior `ALCHEMY_PLUGINS` (including absence) once and restore it in `on_exit`.

`runtime_plugins_config_test.exs` evaluates `config/runtime.exs` with `Config.Reader.read!/2`, mirroring `apps/alchemy_web/test/runtime_config_test.exs`. S1: `env: :test` and `ALCHEMY_PLUGINS=alchemy_web`; `Keyword.get(config, :alchemy_runtime, [])` has no `:plugins` key. S3: table over `{:prod, nil}`, `{:prod, ""}`, `{:dev, nil}`, `{:dev, ""}`; each read has no `:alchemy_runtime, :plugins` entry and no `:connection` key under `:alchemy_core, AlchemyCore.TcpListener` (only the existing `:port`). S5: `env: :prod` with `alchemy_web` yields `[:alchemy_web]`, and `alchemy_web,alchemy_mccp` yields `[:alchemy_web, :alchemy_mccp]`; also lock trim with `alchemy_web, alchemy_mccp` yielding the same pair. S6: `env: :prod` with `alchemy_web`; `config[:alchemy_core][AlchemyCore.TcpListener][:connection]` has `protocol_handlers: []` and `handlers: []`. S7: `env: :prod` with `alchemy_telnet` yields `[:alchemy_telnet]` and no `:connection` key under the listener. S8: `env: :dev` with `alchemy_web` yields `[:alchemy_web]`. S9: `assert_raise RuntimeError` for `alchemy_web,,alchemy_mccp` and `alchemy_web,`; `Exception.message/1` contains `ALCHEMY_PLUGINS`.

`no_hardcoded_ports_test.exs` covers S12. It scans only `config/runtime.exs` and `apps/alchemy_runtime/test/release_smoke_test.exs`, in the style of `secret_key_base_test.exs`. Flag a line that mentions `WEB_PORT`, `MUD_PORT`, or `DB_PORT` and supplies a fallback: `System.get_env/2` (a second argument), `||` followed by an integer, or a case/cond clause that returns an integer literal for that variable. Do not flag the validation range `1..65_535`, the `1_000` connect timeout, module timeouts, or `WEB_BIND`'s `"127.0.0.1"` default.

Restructure `release_smoke_test.exs` in place per the S4 decision. Keep `setup_all` as the single build. Add the `boot_and_inspect/1` and `stop_and_wait/1` helpers. Extend `@inspect_expr` with `plugin_child_ids` and add `@health_expr`, which runs `Application.ensure_all_started(:inets)` and GETs `/health` via `:httpc` at `System.get_env("WEB_BIND") || "127.0.0.1"` and `System.get_env("WEB_PORT")` (no port default), returning `health_status` and binary `health_body`.

- S10/S11 test (the existing test, renamed): env adds `{"ALCHEMY_PLUGINS", "alchemy_web"}`. Assert HTTP 200, body `{"status":"ok"}`, `result.plugins == [:alchemy_web]`, `{:plugin, :alchemy_web}` in `plugin_child_ids`, `plugin_children >= 1`, unchanged `@start_order`, `repo_port` equal to `String.to_integer(db_port)`, and the existing TCP connect, database name, and `SELECT 1` checks. Replace the `[:alchemy_telnet]` and `plugin_children == 0` assertions. Stop the daemon and wait before the test returns.
- S4 test (new): env sets `{"ALCHEMY_PLUGINS", nil}`. Boot through the same helper, assert `result.plugins == [:alchemy_telnet]`, `result.listener_alive`, and unchanged `@start_order`. Do not run `@health_expr`. Stop the daemon and wait before the test returns.

Keep `@moduletag timeout: 300_000` and `async: false`. Do not hard-code which test runs first.

Rerun `apps/alchemy_runtime/test/plugin_list_test.exs` with no edits (S2). Leave `release_applications_test.exs` unmodified.

Expected red/green before Task 2: S2 and S12 are green (the test list is already `[]`, and the two scanned files already have no port fallback). S1 and S3 are green because `runtime.exs` writes neither key today; the tests lock the gate and the no-override contract. S4 is green because the release already boots `[:alchemy_telnet]`; it guards against an explicit `[]` regression. S5, S6, S7, S8, and S9 fail because the key is missing or the blank input does not raise; S7's no-`:connection` half passes but its plugin-list half fails. S10 and S11 fail because the release ignores the variable, reports no plugin child, and serves no `/health`. Compile failures are not an acceptable red; assertion failures are.

### Task 2. Parse ALCHEMY_PLUGINS and load :inets for the smoke probe
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** config/runtime.exs, mix.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12

Implement the runtime decisions in `config/runtime.exs` after the existing `MUD_PORT` listener `:port` config, so the later `:connection` merge does not drop `:port`. Do not give `DB_PORT`, `MUD_PORT`, or `WEB_PORT` a default. Do not write `:plugins` when `config_env() == :test`. Write nothing when the variable is unset or `""`. Add `inets: :load` to the `alchemy` release applications in the root `mix.exs` as one new line and change nothing else in that list. Do not edit tests, `config/config.exs`, `config/test.exs`, the web manifest, `AlchemyWeb.Supervisor`, the health route, or `release_applications_test.exs`.

If the web subtree fails during S10, fix the plugin list, the listener clear, and the `:inets` load line. Do not redesign `AlchemyWeb.Supervisor`; report a deadlock or missing release dependency instead of patching that module. `plugin_list_test.exs` must still pass because the test boot never takes the non-test branch.

### Task 3. Document ALCHEMY_PLUGINS and the WEB_PORT test bind
**Role:** tech-writer
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** README.md
**Covers:** S13

Update `README.md` only. In the same style as the `MUD_PORT` sentences, state that `WEB_PORT` is required, has no default, must be an integer from 1 through 65535, and that `MIX_ENV=test` still requires it while the HTTP listener binds port `0`. `WEB_BIND` defaults to `127.0.0.1`. Add an `ALCHEMY_PLUGINS` section next to the `MUD_PORT` / `WEB_PORT` / Release material. The section states: the variable is optional; unset or empty means the committed list in `config/config.exs` is used, which today is `[:alchemy_telnet]`; a set value is a comma-separated list of application names, trimmed, order preserved, that replaces the committed list at boot; a blank segment raises; it applies whenever `MIX_ENV` is not `test` (`dev` and `prod` included) and does not change `config/test.exs`. A set list that should keep baseline telnet must include `alchemy_telnet`. A set list without `alchemy_telnet` also clears the listener `protocol_handlers` and `handlers` so `MUD_PORT` still accepts connections. Update the Plugins, baseline-telnet, and web-health paragraphs that say the release enables web only by editing `config/config.exs`, so they also describe `ALCHEMY_PLUGINS` (for example `ALCHEMY_PLUGINS=alchemy_telnet,alchemy_web`). Leave the `curl` health example and the committed config snippets that show the `sys.config` shape.

### Task 4. Validate the contract and full suite
**Role:** qa
**Tier:** pool
**Wave:** 3
**Depends on:** 2, 3
**Files:** none
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13

Run the new runtime config test, the port scan, `release_smoke_test.exs` (both boots), `plugin_list_test.exs`, and `release_applications_test.exs`. Fix failures in Task 2 and Task 3 files only; do not loosen Task 1. Then run `mix test`, `MIX_ENV=test mix compile --warnings-as-errors`, and `mix format --check-formatted` with ports exported from `.env.worktree`. Read `README.md` for S13. Inspect `git diff` for a changed committed plugin list, an explicit `[]` for unset input, a health-route or supervisor edit, a numeric port fallback, a `mix.exs` change beyond the `inets: :load` line, or `String.to_atom` on an unchecked string. The controller dispatches the cheapest-tier QA full-suite pass once before the PR. No manual product sign-off.

## Risks

- **Unset must stay a no-op.** An implementation that writes `[]`, or rewrites `[:alchemy_telnet]`, for unset or empty input passes most isolated reads but changes every default boot. S3 checks the isolated eval writes nothing; S4 checks a real release boot keeps `[:alchemy_telnet]`.
- **Listener clear is load-bearing.** S10's TCP connect depends on replacing `protocol_handlers` and `handlers` when a set list omits `:alchemy_telnet`. Shipping the plugin list alone leaves the permanent listener down. Clearing on any set value fails S7.
- **Two boots share one node name and port set.** S4 and S10 reuse `RELEASE_NODE`, `MUD_PORT`, and `WEB_PORT`. If a daemon is not fully stopped before the next boot, the second `daemon` fails or the rpc hits the wrong node. `stop_and_wait/1` must poll until `pid` fails and `MUD_PORT` refuses connections, and each boot first asserts no daemon is answering.
- **`:inets` is an assumption.** No app depends on it today. S10 confirms `Application.ensure_all_started(:inets)` works in the `alchemy` release after `inets: :load`. If the release already contains `:inets` through a transitive app, do not add a duplicate entry.
- **Root `mix.exs` overlap with T85.** The sibling worktree T85 (account-credentials) also edits the `alchemy` release applications list. Our change is the single `inets: :load` line, so a rebase conflict, if any, is a one-line merge that keeps both entries.
- **Web subtree in a release.** Peer tests already boot `AlchemyWeb.Supervisor`. S10 is the first prod-release boot of that subtree. A deadlock starting `:alchemy_core` from the plugin, or a missing Phoenix/Bandit path, is reported rather than patched in the supervisor.
- **Atom table.** Shape-checked `String.to_atom/1` still interns every distinct valid name an operator puts in the boot env. That happens once per boot. Do not move this parse onto a request path.
- **Smoke runtime and ports.** The release test builds a prod release once and boots it twice against real `DB_PORT`, `MUD_PORT`, and `WEB_PORT`. Two worktrees collide if those come from literals instead of `.env.worktree`. Keep `@moduletag timeout: 300_000`; it applies per test, so each boot (up to 90s to come up, plus stop-and-wait) has its own budget. Watch total wall time in Task 4. `on_exit` must stop the daemon and restore `ALCHEMY_PLUGINS`.
