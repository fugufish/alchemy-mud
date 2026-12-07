# Plan: Health endpoint
**Status:** Draft
**Task:** T54 Health endpoint (#54)
**PRD:** GitHub issue #54@2b97cc4
**User-visible:** no — the unauthenticated endpoint is an operational health probe; all approved scenarios are automated and require no UX sign-off.

## Global constraints

Sources: issue #54's AC1–AC11 and out-of-scope list (issue text relayed by the controller after `maestro issue get 54` could not reach GitHub), and approved `qa-plan.md` @ `51b11f5` (S1–S11). There is no task PRD file, architecture file, brief, or UX document. Task 1 alone writes the tests for every scenario. S10 and the `alchemy_runtime` part of S11 already exist and stay unmodified; their purpose is regression protection, not an initially red test. S11's existing `no_socket_test.exs` must be extended. All later work must pass these tests without weakening them.

**Verified in this worktree at `51b11f5`.** These are code facts, not proposed changes.

- `config/runtime.exs` already requires `DB_PORT` and `MUD_PORT`, parses `MUD_PORT` as an integer in `1..65_535`, and configures `AlchemyCore.TcpListener` to listen on port `0` in tests. It has no `WEB_PORT` or `WEB_BIND` configuration. `.env.worktree` has assigned `DB_PORT`, `MUD_PORT`, and `WEB_PORT`; no number belongs in source or tests.
- `config/config.exs` commits `config :alchemy_runtime, :plugins, []`. `apps/alchemy_web/mix.exs` currently depends only on `:alchemy_core`, has `plugin_manifest: AlchemyWeb.Manifest`, and has no application callback. Its manifest currently has `children: []`. Its existing no-socket test asserts starting the bare app opens no listener.
- `AlchemyCore.PluginSupervisor` reads that plugin list, loads/validates manifests, then starts a `PluginWorkerSupervisor` only for nonempty child lists. It precedes `AlchemyCore.TcpListener` in `AlchemyCore.Application`'s child order. A worker's initial bind failure aborts core boot before the TCP listener starts. `PluginWorkerSupervisor` has `:one_for_one`, `max_restarts: 3`, `max_seconds: 5`, and is a temporary child of `PluginSupervisor`.
- `AlchemyCore.TestPluginStartup.with_peer/2` loads synthetic `TestFixtures` application specs and cannot load the real `:alchemy_web`. `plugin_loader_web_plugin_test.exs` demonstrates the necessary sibling compile, ebin path, peer start, app env copy, and `:peer.stop/1` cleanup. `AlchemyCore.Transport.ThousandIsland.listener_port/1` already uses `ThousandIsland.listener_info/1` to inspect a bound port.
- `apps/alchemy_core/test/dependency_graph_test.exs` already forbids core reaching `:alchemy_web` and `:phoenix`. `apps/alchemy_runtime/test/plugin_list_test.exs` asserts the committed list is empty. `mix.lock` has neither Phoenix nor Bandit. `bin/setup` is idempotent database setup but does not fetch Hex packages.
- `AlchemyCore.Notifier.metrics/0` queries the database and reports a snapshot; `SessionRoutes` holds bindings in its GenServer state. The event bus emits telemetry for rejected events and failed handlers/subscribers, but a successful dispatch has no general dispatch telemetry event. A zero-event assertion alone therefore cannot prove that no dispatch happened.

**Product and boundaries.** Add a single `GET /health` response: status 200, JSON content type, `{"status":"ok"}`. Use Phoenix's endpoint and router with `Bandit.PhoenixAdapter` explicitly configured; do not pull Cowboy in. Put Phoenix, Bandit, and any direct JSON dependency on `alchemy_web` only. Keep the app callback absent; the manifest's only child is `AlchemyWeb.Supervisor`, whose children are `Phoenix.PubSub` then `AlchemyWeb.Endpoint`, with `:rest_for_one`. The endpoint must start its HTTP server when supervised as a plugin, bind `WEB_BIND` (default `127.0.0.1`), and use `WEB_PORT` except that `MIX_ENV=test` listens on `0`. `WEB_PORT` remains required and validated even in tests. `SECRET_KEY_BASE` remains optional; configure no sessions, CSRF, channels, or signed features. Keep the committed plugin list `[]`. No asset pipeline, release plugin-list work, EventBus/PubSub bridge, outbound receiver, or public-bind origin policy in this task.

**Setup and test baseline.** Read ports from `.env.worktree` or the assigned environment; request missing assignments through `maestro ports`. Run `mix deps.get` after adding Phoenix/Bandit so `mix.lock` records resolved versions, then run `bin/setup` from the umbrella root. `bin/setup` can be rerun safely, but is not a substitute for `mix deps.get`. Run selected tests and then the full `mix test`; do not edit `AlchemyCore.DependencyGraphTest` or `AlchemyRuntime.PluginListTest`. Before the PR the controller must dispatch QA on the cheapest cloud tier for one full-suite run. No manual sign-off, seed data, account, stub, or flag is needed.

### Decision: parse and bind web configuration at runtime

In `config/runtime.exs`, parse `WEB_PORT` with the same missing/invalid rules as `MUD_PORT`: no fallback, integer 1–65535, and an error naming `WEB_PORT`. Read `WEB_BIND` with a `127.0.0.1` default and convert the host to the IP tuple Bandit expects; use the configured host for both the listener and its documented URL where applicable. Configure `AlchemyWeb.Endpoint` with `adapter: Bandit.PhoenixAdapter`, `server: true`, and `http: [ip: ..., port: if(config_env() == :test, do: 0, else: web_port)]`. Assert the actual bound address and port through Bandit's Thousand Island listener in the peer, not from the configured `WEB_PORT`. Preserve the explicit bind override in S7 as a peer-only exception.

Rejected: a default web port, a literal test port, or relying on Phoenix's default server adapter. Each violates an issue requirement or risks Cowboy startup.

### Decision: keep endpoint lifecycle inside the plugin subtree

Update the manifest to `children: [AlchemyWeb.Supervisor]`. `AlchemyWeb.Supervisor.init/1` returns the two children in order under `:rest_for_one`. `Phoenix.PubSub` starts first so the endpoint can use it; the endpoint is the only HTTP server child. Do not add `AlchemyWeb.Application` or a root application child. A bind failure must propagate through `PluginWorkerSupervisor` and fail `AlchemyCore.PluginSupervisor` before the core TCP listener starts. Repeated endpoint/PubSub worker crashes use the existing worker-supervisor restart budget; the temporary web subtree then stays down while core TCP remains alive.

Rejected: starting Bandit from the application callback or changing core's supervisor strategy/restart limits. Those bypass plugin gating or change other plugins' reliability contract.

### Decision: serve health without application state

Use a minimal Phoenix router/endpoint route to send the constant JSON response. Keep the route unauthenticated and free of repo, notifier, event bus, session, and PubSub calls. A JSON encoder dependency is unnecessary if the route emits the fixed JSON bytes with an explicit JSON content type; if the chosen Phoenix response API needs an encoder, add the minimum dependency to `alchemy_web` and lock it there. S5 must measure repo queries and state changes only during the request, not during its own before/after `Notifier.metrics/0` calls. Attach telemetry in the peer for available event-bus failure/drop signals and instrument or trace the actual `EventBus.dispatch/2` call path for the missing success signal; compare `SessionRoutes` bindings in the same peer before/after. Remove telemetry handlers/traces on every exit.

Rejected: querying the database inside `/health` or equating absence of failure telemetry with absence of dispatch. The former violates AC5; the latter would be an incomplete assertion.

### Decision: boot the real plugin in isolated peers

Extend `apps/alchemy_core/test/support/plugin_startup.ex` with a separate real-app peer path (or a sibling helper in core test support) used by S3/S4/S5/S6/S7/S8. Compile `apps/alchemy_web` once from test setup after ExUnit has begun, following `plugin_loader_web_plugin_test.exs`, then ensure its ebin is on the peer code path. Load real `:alchemy_web` using its compiled `.app` via `Application.load/1`; never pass it to `TestFixtures.spec/1`. Copy core/runtime/logger/repo dependencies and the web endpoint's runtime app env into the peer, then override only that peer's `:alchemy_runtime, :plugins` with `[:alchemy_web]`. S6 explicitly removes any `SECRET_KEY_BASE` setting in the peer. S7 overrides the peer endpoint's `http:` port with a held busy socket. Always stop the peer and restore any temporary parent code-path change. Keep peer tests `async: false`; put no `:alchemy_web` dependency in `alchemy_core/mix.exs`.

Rejected: teaching the synthetic-fixture helper to treat `:alchemy_web` as a fixture, or changing the parent VM's committed plugin list. The former does not exercise the real `.app` manifest; the latter leaks into later umbrella child suites.

## Waves

Four sequential waves. Task 1 is alone in wave 1 and owns all test edits. Later tasks share no wave because the dependency/configuration change must be available before the endpoint compiles, and final verification depends on both. Reuse existing tests as regression guards without editing them. `mix.lock` is expected to change when `mix deps.get` resolves Phoenix/Bandit; T46 and protocol-plugin work may also touch the lock or root release list, so preserve concurrent entries during merge.

### Task 1. Write the failing tests for S1–S11
**Role:** qa
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_web/test/runtime_config_test.exs, apps/alchemy_web/test/endpoint_bind_test.exs, apps/alchemy_web/test/health_controller_test.exs, apps/alchemy_web/test/health_side_effects_test.exs, apps/alchemy_web/test/secret_key_base_test.exs, apps/alchemy_web/test/supervisor_test.exs, apps/alchemy_web/test/no_socket_test.exs, apps/alchemy_core/test/plugin_supervisor_bind_failure_test.exs, apps/alchemy_core/test/plugin_supervisor_crash_test.exs, apps/alchemy_core/test/support/plugin_startup.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11

Write all new tests against the final contract. S1/S2 evaluate `runtime.exs` through `Config.Reader.read!/2` with `MUD_PORT`/`DB_PORT` present, table-driven invalid `WEB_PORT` values, and restored process environment. S3 boots real web in a peer, proves loopback binding and OS-assigned port distinct from the numeric `WEB_PORT`. S4 performs a real HTTP GET and decodes the JSON. S5 observes the four side channels around that request, accounting for the test's own metrics queries and the lack of success-dispatch telemetry. S6 boots with no secret and scans committed config/web/release source for a literal assignment. S7 holds an OS-assigned TCP port open, overrides only the peer endpoint's HTTP port, and asserts failed core boot and absent TCP listener. S8 kills a web child four times inside the five-second window, monitors the web subtree for `:shutdown`, and proves core TCP still accepts. S9 inspects `AlchemyWeb.Supervisor.init/1`'s ordered specs and strategy. Extend `no_socket_test.exs` for S11's empty plugin supervisor/absent web supervisor and socket snapshot. Rerun S10's existing `dependency_graph_test.exs` and S11's existing `plugin_list_test.exs` without edits.

The real-app peer support may compile `alchemy_web` on first use after ExUnit startup, using the existing T52 sibling-compile pattern. It must copy the new web runtime env and distinguish real `.app` loading from synthetic fixture loading. Make each test clean its peer, held socket, handlers/traces, env changes, and code path in `after`/`on_exit`. Expect S1–S9 to fail before implementation, while S10 and the existing S11 guards stay green; compile failures caused by the not-yet-added Phoenix modules are acceptable at this red stage. Do not weaken a test merely to make the pre-implementation run compile.

### Task 2. Add web dependencies and runtime configuration
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_web/mix.exs, config/runtime.exs, mix.lock
**Covers:** S1, S2, S3, S6, S10, S11

Add `{:phoenix, ...}` and `{:bandit, ...}` as web-only Mix dependencies, choosing compatible current stable versions during `mix deps.get`; do not add them to core or runtime. Do not add Cowboy or asset tooling. Add the required `WEB_PORT` parser and `WEB_BIND` default in `runtime.exs`, with test listener port `0` and explicit Bandit adapter/server settings. Keep `config :alchemy_runtime, :plugins, []` in `config/config.exs` untouched. Fetch Hex packages with `mix deps.get` and commit the resulting `mix.lock` once; avoid replacing unrelated lock entries from sibling work.

### Task 3. Implement the supervised Bandit health endpoint
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 2
**Files:** apps/alchemy_web/lib/alchemy_web/manifest.ex, apps/alchemy_web/lib/alchemy_web/supervisor.ex, apps/alchemy_web/lib/alchemy_web/endpoint.ex, apps/alchemy_web/lib/alchemy_web/router.ex
**Covers:** S3, S4, S5, S6, S7, S8, S9, S11

Give the manifest exactly one child, `AlchemyWeb.Supervisor`; add the ordered `Phoenix.PubSub` and `AlchemyWeb.Endpoint` specs under `:rest_for_one`. Expose only the constant `GET /health` JSON route. The app callback remains absent. Use no session/CSRF plugs or secret requirement and no repo/notifier/event-bus interaction. Verify Phoenix starts Bandit for the endpoint and that the bound listener can be inspected in the peer tests. Keep core's plugin worker supervisor unchanged.

### Task 4. Validate the contract and full suite
**Role:** qa
**Tier:** pool
**Wave:** 4
**Depends on:** 3
**Files:** none — verification only
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11

Run the selected T54 tests plus `apps/alchemy_core/test/dependency_graph_test.exs` and `apps/alchemy_runtime/test/plugin_list_test.exs`; resolve implementation failures in Task 2/3 files without changing test expectations. Then run `mix test`, `MIX_ENV=test mix compile --warnings-as-errors`, and `mix format --check-formatted` with assigned ports. Inspect `git diff` for unexpected core dependency changes, committed secrets, a changed plugin list, Cowboy/asset packages, or hard-coded ports. Have the controller dispatch the required cheapest-tier QA full-suite pass once before PR. No manual sign-off is needed.

## Risks

- **Real peer startup.** Core's existing fixture helper cannot boot `alchemy_web`; the new path must load the real compiled `.app` and copy web runtime env. If Bandit's listener-info API differs from Thousand Island's core adapter use, inspect the resolved Bandit version and use its supported listener process accessor before asserting S3/S7.
- **S5 observation accuracy.** `Notifier.metrics/0` itself queries Postgres and its age field can change between snapshots. Measure query telemetry only across the HTTP request, and compare stable queue counts and session bindings. Add a direct dispatch trace where telemetry has no success event.
- **S8 timing.** Four kills must occur inside five seconds; monitor for subtree exit instead of sleeping and polling. The test must show the core TCP listener still accepts after the temporary web subtree stays down.
- **Dependency and merge conflicts.** `mix.lock` gains Phoenix/Bandit and transitive packages. T46 changes root `mix.exs`; T43 changes entity files; T7/T9/T10/T11/T12/T13/T16 add protocol plugin apps. Preserve their changes in merges and do not plan edits in sibling worktrees.
- **Issue retrieval.** Direct `maestro issue get 54` failed due GitHub connectivity. The controller supplied the issue text; compare against the live issue again when connectivity returns before final approval if it has changed.
