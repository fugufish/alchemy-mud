# Plan: Web secret and account token
**Status:** Approved
**Task:** T91 Web secret and account token (#91)
**PRD:** none — task issue #91@4e9feb6 and approved `qa-plan.md`@6e26738 are the requirements. No architecture or UX document exists.
**User-visible:** no — this adds an internal token API and a web-plugin boot gate; no page or route is added.

## Global constraints

Sources: confirmed issue #91 at the supplied revision, the controller's decision on issue #17, and approved QA scenarios S1–S7. The QA plan and current source were read locally. Task 1 alone owns all new or changed tests for S1–S7; later tasks implement against those tests without weakening them. No code or tests are changed by this plan.

No seed data, throwaway accounts, flags, service stubs, reset procedure, or user sign-off assets are needed. Tests use generated account ids, expiry times and secrets; peer-boot helpers own process cleanup. No literal secret is committed. `SECRET_KEY_BASE` is required only when `AlchemyWeb.Supervisor` boots the web plugin, before the endpoint starts. Telnet and accounts do not read it at boot. Keep `/health` unchanged and add no route, controller, template, session or login endpoint. Do not add Phoenix, Plug or Bandit to `alchemy_accounts`.

### Verified project facts and architectural assumptions

- `AlchemyWeb.Supervisor.start_link/1` starts web library applications and then supervises PubSub before `AlchemyWeb.Endpoint`. `config/runtime.exs` currently configures the endpoint without a secret. `AlchemyWeb.Router` has only `GET /health`.
- `AlchemyCore.PluginSupervisor` starts each plugin's `PluginWorkerSupervisor` as a child during core startup. A normal web child-start error aborts core startup before `AlchemyCore.TcpListener` starts; the existing bind-failure test asserts this. The plugin worker child spec has `restart: :temporary`, but that protects core after startup, not during child initialization.
- `AlchemyCore.TestPluginStartup.with_web_peer/2` currently mutates the parent's OS environment for `unset_env_vars` before spawning a peer, then restores it. It does not supply a valid secret by default. The accounts dependency graph test already rejects web-stack dependencies.
- Architectural assumption to test in Task 1: OTP wraps a tagged web child refusal as `{:error, {:shutdown, {:failed_to_start_child, _id, {:plugin_unavailable, reason}}}}` at `PluginWorkerSupervisor.start_link/1`. A synthetic fixture test must pin this shape. Other failures, especially HTTP bind failure, must retain their current behavior.

### Decisions

#### Secret source and boot boundary

`AlchemyAccounts.Token` reads `System.get_env("SECRET_KEY_BASE")` at each `issue` and `verify` call. It has no boot hook and no cached or default secret. `AlchemyWeb.Supervisor.start_link/1` independently reads the same OS variable and returns `{:error, {:plugin_unavailable, :invalid_secret_key_base}}` for missing, empty or `byte_size(secret) < 64`, before `start_library_apps/0` or `Supervisor.start_link/3`. A valid 64-byte or longer secret allows normal web startup. The refusal contains no secret value. No setting in endpoint app env can substitute for an absent OS secret. Leave `config/runtime.exs` unchanged so a Telnet-only boot never requires the variable.

Rejected: reading at `alchemy_accounts` boot, which would make the accounts-only plugin depend on a web deployment secret; a second application-env secret source, which could disagree with the OS value and remove the single source of truth; allowing a failed web child to propagate as a normal start error, which currently aborts core and its TCP listener.

#### Token API, wire format and clock

Use `AlchemyAccounts.Token.issue(account_id, expires_at, opts \\ [])` and `verify(token, opts \\ [])`. `account_id` must be a canonical 36-byte UUID string that round-trips through `Ecto.UUID.cast/1`; `issue` returns `{:error, :invalid_input}` otherwise. `expires_at` is a nonnegative integer Unix second whose canonical decimal representation is 1–12 digits with no leading zeros (except `0`). `issue` returns `{:ok, token}` or `{:error, :invalid_secret | :invalid_input}`; `verify` returns `{:ok, account_id}` or `{:error, :invalid_secret | :invalid_token | :expired}`. A decoded id that fails the canonical UUID check returns `:invalid_token`. The optional `:now` is a zero-argument function returning integer Unix seconds, defaulting to `System.system_time(:second)`, and is invoked once per call. A token is valid only while `now < expires_at`; equality is expired. Do not use sleep in expiry tests.

Wire format: `v1.<base64url(account_id, no padding)>.<canonical decimal expiry>.<base64url(32-byte HMAC, no padding)>`. Base64url cannot contain `.`. Derive `key = :crypto.mac(:hmac, :sha256, secret, "alchemy_accounts.token.v1")`, then sign the exact ASCII bytes of the first three fields, including the version and separators, with `:crypto.mac(:hmac, :sha256, key, signed_bytes)`. The raw secret is never the token HMAC key. Verification first checks structure, canonical encodings, field limits, version, decoded canonical UUID and 32-byte signature length; then it compares equal-length MAC bytes with `:crypto.hash_equals/2`, never `==`. Only after a valid MAC may it evaluate expiry and return `:expired` when `now >= expires_at`. It never acts on unauthenticated fields or exposes an id before valid MAC and expiry checks. No DB lookup or migration is needed.

Rejected: ambiguous concatenation of id and expiry, which can shift field boundaries; `Plug.Crypto`, which crosses the accounts dependency boundary; a global clock override, which makes concurrent tests unsafe; a secret passed as a public option, which could silently disagree with the web gate.

#### Plugin failure isolation

`AlchemyCore.PluginWorkerSupervisor.start_link/1` maps only `{:error, {:shutdown, {:failed_to_start_child, _id, {:plugin_unavailable, reason}}}}` to `:ignore`, logs the plugin id and `inspect(reason)` without secret values, and passes every other error through unchanged. Core recognizes the generic `:plugin_unavailable` contract and never mentions `:invalid_secret_key_base`. `AlchemyCore.PluginSupervisor` can then finish starting without the refused plugin child. Update both core supervisor moduledocs to state this startup behavior, and update `AlchemyWeb.Supervisor`'s moduledoc to state its pre-start secret gate. A synthetic fixture plugin must prove `{:plugin_unavailable, :x}` is skipped and `{:error, :other}` still aborts. The existing web bind-failure test must keep asserting a bind failure under a valid secret, never a `:plugin_unavailable` refusal.

Rejected: returning `:ignore` from `AlchemyWeb.Supervisor` alone, which leaves an empty web plugin container that appears started; deferring all plugin starts until after core boot, which changes bind-failure behavior and broadens startup semantics.

### Verification and operations

`mix test` is the full-suite gate. Before the PR, dispatch QA on the cheapest cloud tier to run it once. Use `.env.worktree` for assigned ports; never hard-code a port. Run `mix format --check-formatted` and inspect `git diff` and reviewer feedback. No migration, deployed state conversion or new service is required. `token_test.exs` is one `async: false` module that owns every parent-VM `SECRET_KEY_BASE` mutation and restores it in `on_exit`; this overrides the QA plan's S6 async note. Peer tests pass environment overrides to `:peer.start_link` and stop the peer. Generate OS-safe ASCII secrets from runtime randomness and check their exact byte sizes; raw random bytes may contain NUL and cannot reliably be put in an OS environment variable. Extend the literal-secret scan globs to `apps/alchemy_accounts/**/*.{ex,exs}` and `apps/alchemy_core/test/support/plugin_startup.ex`.

## Waves

### Task 1. Write scenario tests
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_accounts/test/token_test.exs, apps/alchemy_accounts/test/dependency_graph_test.exs, apps/alchemy_web/test/secret_key_base_test.exs, apps/alchemy_web/test/health_controller_test.exs, apps/alchemy_web/test/router_routes_test.exs, apps/alchemy_core/test/support/plugin_startup.ex, apps/alchemy_core/test/support/fixture_plugins.ex, apps/alchemy_core/test/plugin_unavailable_startup_test.exs, apps/alchemy_core/test/plugin_supervisor_bind_failure_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7

- Write all automated scenario assertions before implementation. S1 checks 64- and 128-byte runtime-generated secrets. S2 changes each encoded field independently and tests `now` immediately before, at and after expiry, including that a bad MAC cannot return `:expired`. S3 checks unset, empty, 1-byte and 63-byte secrets and explicit errors from issue and verify. Put every Token env mutation in one `async: false` `token_test.exs` module, restoring values in `on_exit`.
- Change `with_web_peer/2` to supply a runtime-generated ASCII secret of at least 64 bytes by default, unless the caller passes `unset_env_vars: ["SECRET_KEY_BASE"]` or its own `set_env_vars` entry for that name. Prefer OTP 29 `:peer.start_link`'s `env:` option, including `{name, false}` to unset, so the parent VM environment is never mutated. Keep existing `health_controller_test.exs`, `health_side_effects_test.exs`, `endpoint_bind_test.exs`, `plugin_supervisor_crash_test.exs`, `plugin_supervisor_bind_failure_test.exs` and `plugin_loader_web_plugin_test.exs` passing. Update the bind-failure test to use a valid secret and assert the failure is a bind failure, not `{:plugin_unavailable, _}`.
- S4 boots the real compiled web peer with `[:alchemy_web, :alchemy_telnet, :alchemy_accounts]`; extend the helper's ebin/app closure as needed. Test missing and 63-byte secrets. Assert core and `TcpListener` are up, `{:plugin, :alchemy_web}` is absent, and the Telnet registration (for example `:telnet_baseline` protocol handler) is present. Telnet and accounts have no worker children, so do not require their pids. If accounts loading in the peer is impractical because of Argon2 NIF/Repo dependencies, limit this test to `[:alchemy_web, :alchemy_telnet]` and record that reason in the test; S6 still verifies accounts alone. Add a separate core test using `with_peer/4` and `TestFixtures`: `{:error, {:plugin_unavailable, :x}}` skips a synthetic plugin, while `{:error, :other}` aborts startup.
- S5 supplies a generated valid secret and asserts unauthenticated `GET /health` remains 200 with JSON `{"status":"ok"}`. S6 exercises Token with accounts alone and keeps the compiled `.app` dependency assertions. S7 asserts the router exposes only the pre-existing `/health` path and no login/auth route or controller/template addition. Extend the literal-secret source scan globs as specified above.
- The suite must be red for the new secret and Token behavior after Task 1. S5 and S7 are regression assertions of already-correct behavior and may pass before implementation; keep them in the first wave nonetheless. Avoid test compile warnings from the not-yet-existing Token module by using dynamic calls or equivalent.

### Task 2. Implement the accounts token
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** Task 1
**Files:** apps/alchemy_accounts/lib/alchemy_accounts/token.ex, apps/alchemy_accounts/mix.exs
**Covers:** S1, S2, S3, S6

- Implement the exact API, canonical UUID and expiry validation, derived HMAC key, constant-time comparison, per-call secret read, explicit error results and per-call clock seam above. Keep the module independent of Phoenix, Plug, Bandit and web app configuration. Keep invalid input, malformed token and secret failures closed without exceptions or secret-bearing logs. Add `:crypto` to `extra_applications` in `apps/alchemy_accounts/mix.exs`; feature T90 may edit that file too, so whichever change merges second must rebase.
- Run the accounts token and dependency tests with direct Token calls after implementation; inspect the diff. No migration is needed.

### Task 3. Gate web startup and isolate the tagged refusal
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** Task 1
**Files:** apps/alchemy_web/lib/alchemy_web/supervisor.ex, apps/alchemy_web/README.md, apps/alchemy_core/lib/alchemy_core/plugin_worker_supervisor.ex, apps/alchemy_core/lib/alchemy_core/plugin_supervisor.ex
**Covers:** S4, S5, S7

- Validate the OS secret in `AlchemyWeb.Supervisor.start_link/1` before starting web libraries or the endpoint; return the agreed tagged refusal without exposing the secret. Translate only the exact generic tagged child-start failure shape to `:ignore` in `PluginWorkerSupervisor.start_link/1`, logging plugin id and `inspect(reason)`; pass all other errors through. Update the three supervisor moduledocs. Confirm the web plugin is absent while core/TCP and other plugins continue. Preserve the ordinary bind-failure behavior and child restart semantics. Add a short `apps/alchemy_web/README.md` note on exporting `SECRET_KEY_BASE` for local web boot, with generation examples such as `mix phx.gen.secret` or `openssl rand -base64 64` and no literal value.
- Run focused web/core startup tests, then the full `mix test` gate, formatting check and reviewer diff. S5 and S7 require no production route changes.

## Risks

- OTP nests child-start errors; the exact tag path must be established by the synthetic core test before implementing the narrow `:ignore` translation. An overbroad match could hide unrelated plugin failures.
- The approved S4 isolation expectation differs from the current bind-failure startup contract. Both behaviors need focused regression coverage so a missing secret cannot stop core and a real bind failure is not silently skipped.
- OS environment mutation is process-global in the parent test VM. Confine it to the serialized Token test module and restore each value; the web peer helper sets or unsets only the peer's environment.
- Task 2 and Task 3 share wave 2 but have disjoint files. T90 may also change `apps/alchemy_accounts/mix.exs`; rebase the later merge and retain `:crypto`.
