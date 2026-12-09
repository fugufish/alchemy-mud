# Plan: Web secret and account token
**Status:** Draft
**Task:** T91 Web secret and account token (#91)
**PRD:** none — task issue #91@4e9feb6 and approved `qa-plan.md`@6e26738 are the requirements. No architecture or UX document exists.
**User-visible:** no — this adds an internal token API and a web-plugin boot gate; no page or route is added.

## Global constraints

Sources: issue #91 at the supplied revision, the controller's decision on issue #17, and approved QA scenarios S1–S7. GitHub issue lookup failed in this worktree, so the issue body itself is not independently verified here. The QA plan and current source were read locally. Task 1 alone owns all new or changed tests for S1–S7; later tasks implement against those tests without weakening them. No code or tests are changed by this plan.

No seed data, throwaway accounts, flags, service stubs, reset procedure, or user sign-off assets are needed. Tests use generated account ids, expiry times and secrets; peer-boot helpers own process cleanup. No literal secret is committed. `SECRET_KEY_BASE` is required only when `AlchemyWeb.Supervisor` boots the web plugin, before the endpoint starts. Telnet and accounts do not read it at boot. Keep `/health` unchanged and add no route, controller, template, session or login endpoint. Do not add Phoenix, Plug or Bandit to `alchemy_accounts`.

### Verified project facts and architectural assumptions

- `AlchemyWeb.Supervisor.start_link/1` starts web library applications and then supervises PubSub before `AlchemyWeb.Endpoint`. `config/runtime.exs` currently configures the endpoint without a secret. `AlchemyWeb.Router` has only `GET /health`.
- `AlchemyCore.PluginSupervisor` starts each plugin's `PluginWorkerSupervisor` as a child during core startup. A normal web child-start error aborts core startup before `AlchemyCore.TcpListener` starts; the existing bind-failure test asserts this. The plugin worker child spec has `restart: :temporary`, but that protects core after startup, not during child initialization.
- `AlchemyCore.TestPluginStartup.with_web_peer/2` can remove an OS environment variable before spawning a peer, override peer app env, and restores the parent's environment afterward. It does not yet have a scoped option to set an OS variable. The accounts dependency graph test already rejects web-stack dependencies.
- Architectural assumption to test in Task 1: a tagged refusal returned by `AlchemyWeb.Supervisor.start_link/1` can be recognized by `AlchemyCore.PluginWorkerSupervisor.start_link/1` and translated to `:ignore` for that plugin child. This should let core and its TCP listener finish booting while leaving the web subtree absent. Confirm the exact nested error shape in a focused failing test before implementing. Unrelated failures, especially HTTP bind failure, must retain their current behavior.

### Decisions

#### Secret source and boot boundary

`AlchemyAccounts.Token` reads `System.get_env("SECRET_KEY_BASE")` at each `issue` and `verify` call. It has no boot hook and no cached or default secret. `AlchemyWeb.Supervisor.start_link/1` independently reads the same OS variable and rejects a missing value or `byte_size(secret) < 64` before starting the endpoint. A valid 64-byte or longer secret allows normal web startup. Both return explicit, non-secret error atoms/tuples. The web refusal is tagged `{:plugin_unavailable, :invalid_secret_key_base}` so core can skip only that subtree; the tag never includes the value. No setting in endpoint app env can substitute for an absent OS secret.

Rejected: reading at `alchemy_accounts` boot, which would make the accounts-only plugin depend on a web deployment secret; compile-time or application-env caching, which makes secret changes invisible to subsequent calls; allowing a failed web child to propagate as a normal start error, which currently aborts core and its TCP listener.

#### Token API, wire format and clock

Use `AlchemyAccounts.Token.issue(account_id, expires_at, opts \\ [])` and `verify(token, opts \\ [])`. `account_id` is a binary UUID string and `expires_at` is an integer Unix second. `issue` returns `{:ok, token}` or `{:error, :invalid_secret | :invalid_input}`; `verify` returns `{:ok, account_id}` or `{:error, :invalid_secret | :invalid_token | :expired}`. The optional `:now` is a zero-argument function returning integer Unix seconds, defaulting to `System.system_time(:second)`, and is invoked once per call. A token is valid only while `now < expires_at`; equality is expired. Do not use sleep in expiry tests.

Wire format: `v1.<base64url(account_id, no padding)>.<canonical decimal expiry>.<base64url(32-byte HMAC, no padding)>`. Base64url cannot contain `.`. Sign the exact ASCII bytes of the first three fields, including the version and separators, with `:crypto.mac(:hmac, :sha256, secret, signed_bytes)`. Reject malformed field counts, noncanonical Base64url or expiry encodings, oversized/invalid fields, unsupported versions and wrong-length signatures before accepting any id. Compare equal-length MAC bytes with `:crypto.hash_equals/2`; do not use `==`. Verification exposes the id only after a valid MAC and expiry check. No DB lookup or migration is needed.

Rejected: ambiguous concatenation of id and expiry, which can shift field boundaries; `Plug.Crypto`, which crosses the accounts dependency boundary; a global clock override, which makes concurrent tests unsafe; a secret passed as a public option, which could silently disagree with the web gate.

#### Plugin failure isolation

Only the tagged invalid-secret refusal is translated to `:ignore` by `AlchemyCore.PluginWorkerSupervisor.start_link/1`, so `AlchemyCore.PluginSupervisor` can finish starting without a web child. Do not turn all plugin startup errors into `:ignore`; bind failures and other defects must remain visible and preserve the existing test contract. The web supervisor performs the check before starting web libraries or endpoint. Test the core process, TCP listener, absent web child and unaffected configured siblings in the isolated peer. This is a narrow core interface change required by S4, even though the secret check itself stays in web.

Rejected: returning `:ignore` from `AlchemyWeb.Supervisor` alone, which leaves an empty web plugin container that appears started; deferring all plugin starts until after core boot, which changes bind-failure behavior and broadens startup semantics.

### Verification and operations

`mix test` is the full-suite gate. Before the PR, dispatch QA on the cheapest cloud tier to run it once. Use `.env.worktree` for assigned ports; never hard-code a port. Run `mix format --check-formatted` and inspect `git diff` and reviewer feedback. No migration, deployed state conversion or new service is required. Environment-mutating tests run `async: false` and restore parent state; peer helpers stop peers. Generate OS-safe ASCII secrets from runtime randomness and check their exact byte sizes; raw random bytes may contain NUL and cannot reliably be put in an OS environment variable. The existing source scan should include the new accounts token test/source paths so no literal assignment slips through.

## Waves

### Task 1. Write scenario tests
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_accounts/test/token_test.exs, apps/alchemy_accounts/test/dependency_graph_test.exs, apps/alchemy_web/test/secret_key_base_test.exs, apps/alchemy_web/test/health_controller_test.exs, apps/alchemy_web/test/router_routes_test.exs, apps/alchemy_core/test/support/plugin_startup.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7

- Write all automated scenario assertions before implementation. S1 checks 64- and 128-byte runtime-generated secrets. S2 changes each encoded field independently and tests `now` immediately before, at and after expiry. S3 checks unset, 1-byte and 63-byte secrets and explicit errors from issue and verify. Token env mutations are serialized and restored.
- S4 uses the real compiled web peer, removes `SECRET_KEY_BASE` from the peer OS environment, and separately supplies a 63-byte value. Assert core and TCP listener survive, the web subtree and endpoint are absent, and configured Telnet/accounts siblings do not require the secret. Confirm the tagged failure is distinguishable from the existing HTTP bind-failure test. Extend the peer helper with a scoped `set_env_vars` option that saves and restores parent OS values before/after peer spawn, and extend its web-focused app closure only if needed to load siblings into the peer. Use this option for the valid-secret S5 case too; app-env overrides cannot set an OS secret.
- S5 supplies a generated valid secret and asserts unauthenticated `GET /health` remains 200 with JSON `{"status":"ok"}`. S6 exercises Token with accounts alone and keeps the compiled `.app` dependency assertions. S7 asserts the router exposes only the pre-existing `/health` path and no login/auth route or controller/template addition. Extend the literal-secret source scan to cover new accounts files.
- The suite must be red for the new secret and Token behavior after Task 1. S5 and S7 are regression assertions of already-correct behavior and may pass before implementation; keep them in the first wave nonetheless. Avoid test compile warnings from the not-yet-existing Token module by using dynamic calls or equivalent.

### Task 2. Implement the accounts token
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** Task 1
**Files:** apps/alchemy_accounts/lib/alchemy_accounts/token.ex
**Covers:** S1, S2, S3, S6

- Implement the exact API, canonical wire encoding, HMAC, constant-time comparison, per-call secret read, explicit error results and per-call clock seam above. Keep the module independent of Phoenix, Plug, Bandit and web app configuration. Keep invalid input, malformed token and secret failures closed without exceptions or secret-bearing logs.
- Run the accounts token and dependency tests; inspect the diff. No migration or other accounts file change is needed.

### Task 3. Gate web startup and isolate the tagged refusal
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** Task 2
**Files:** apps/alchemy_web/lib/alchemy_web/supervisor.ex, apps/alchemy_core/lib/alchemy_core/plugin_worker_supervisor.ex
**Covers:** S4, S5, S7

- Validate the OS secret in `AlchemyWeb.Supervisor.start_link/1` before starting web libraries or the endpoint; return the agreed tagged refusal without exposing the secret. Translate only that tagged child-start refusal to `:ignore` in `PluginWorkerSupervisor.start_link/1`. Confirm the web plugin is absent while core/TCP and other plugins continue. Preserve the ordinary bind-failure behavior and child restart semantics.
- Run focused web/core startup tests, then the full `mix test` gate, formatting check and reviewer diff. S5 and S7 require no production route changes.

## Risks

- OTP nests child-start errors; the exact tag path must be established by the S4 test before implementing the narrow `:ignore` translation. An overbroad match could hide unrelated plugin failures.
- The approved S4 isolation expectation differs from the current bind-failure startup contract. Both behaviors need focused regression coverage so a missing secret cannot stop core and a real bind failure is not silently skipped.
- OS environment mutation is process-global in the parent test VM. Serialize those tests, restore each value, and use the peer's environment controls to avoid leaking state between scenarios.
- The source issue could not be fetched during planning. If its body contains constraints beyond the supplied brief and approved QA plan, reconcile them before implementation.
