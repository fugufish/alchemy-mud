# QA Plan: Web secret and account token
**Status:** Approved
**Task:** T91 Web secret and account token (#91)
**PRD:** GitHub issue #91@4e9feb6

## Scenarios

| Id | Scenario | Source | Mode | User-facing | Test |
|---|---|---|---|---|---|
| S1 | With a `SECRET_KEY_BASE` of exactly 64 bytes (and separately 128 bytes) present, issue an `AlchemyAccounts.Token` for a given account id with a future expiry, then verify it before that expiry. Expected: verification returns `{:ok, account_id}` with the same id that was issued, for both byte lengths. | AC1 | automated | n | `apps/alchemy_accounts/test/token_test.exs` — new file; round-trip issue/verify cases with a runtime-generated 64- and 128-byte secret (never a committed literal). |
| S2 | Issue a token, then verify it (a) after flipping one bit in the signature, (b) after flipping one bit in the payload (account id or expiry), and (c) after verifying past the expiry using an injectable/overridable clock. Expected: each case returns a closed-failure error (not the account id, not a crash) and never partially trusts an altered field. | AC2 | automated | n | `apps/alchemy_accounts/test/token_test.exs` — table-driven tamper cases per encoded part, plus an expiry-boundary case using a stubbed clock seam if `Token` exposes one, otherwise an expiry set to already-past. |
| S3 | Call `AlchemyAccounts.Token.verify/1,2` (and issue, if issue also requires the secret) with `SECRET_KEY_BASE` unset, and separately with it set to 1 byte and to 63 bytes. Expected: every case fails closed with an explicit error, never raising an unhandled exception and never falling back to a default secret. | AC2 | automated | n | `apps/alchemy_accounts/test/token_test.exs` — missing/short-secret cases; assert the secret length boundary at 63 vs 64 bytes by byte size, not by character count. |
| S4 | Boot the real compiled `:alchemy_web` plugin in an isolated peer with `SECRET_KEY_BASE` genuinely absent from the OS environment (and separately set to a 63-byte value). Expected: `AlchemyCore.PluginLoader`/`AlchemyCore.PluginSupervisor` fails to start only the `:alchemy_web` subtree; `AlchemyCore` itself and its TCP listener stay up; no other configured plugin (e.g. `:alchemy_telnet`, `:alchemy_accounts`) is required to read `SECRET_KEY_BASE` or is affected. | AC2 | automated | n | `apps/alchemy_web/test/secret_key_base_test.exs` — update the existing "absent SECRET_KEY_BASE" case (currently asserting a successful boot) to assert fail-closed plugin startup instead, using `AlchemyCore.TestPluginStartup.with_web_peer/2`'s `unset_env_vars`/`env_overrides` options; add the 63-byte case alongside it. |
| S5 | Boot the real compiled `:alchemy_web` plugin in an isolated peer with `SECRET_KEY_BASE` present and ≥64 bytes, then issue `GET /health` with no token/credential attached to the request. Expected: the endpoint starts successfully and `/health` returns the same success response (`200`, `application/json`, `{"status":"ok"}`) as before this task, unchanged by the secret's presence. | AC3 | automated | n | `apps/alchemy_web/test/health_controller_test.exs` — extend or add a case that explicitly supplies a valid ≥64-byte `SECRET_KEY_BASE` via `with_web_peer/2`'s `env_overrides`/`omit_nested_keys` options before asserting the existing response shape. |
| S6 | Boot `:alchemy_accounts` alone (no `:alchemy_web` in the configured plugin list) and read its compiled `.app` dependency graph. Expected: `AlchemyAccounts.Token`'s HMAC signing/verification works without `:alchemy_web`, `:phoenix`, `:plug`, or `:bandit` loaded or configured, and the accounts app gains no new Phoenix dependency. | AC2 | automated | n | `apps/alchemy_accounts/test/dependency_graph_test.exs` — the existing forbidden-application list already covers this; add/confirm a case that also exercises `Token.issue/verify` while only `:alchemy_accounts` is loaded (e.g. in `apps/alchemy_accounts/test/token_test.exs`, async, with no web app started). |
| S7 | Search `AlchemyWeb.Router`'s routes and `AlchemyWeb`'s controllers/templates after this task's changes. Expected: no new route, controller, or template implements a login page or any new authentication endpoint; the only web-facing route remains `/health` (plus whatever existed before this task). | AC4 | automated | n | `apps/alchemy_web/test/router_routes_test.exs` — new file; assert `AlchemyWeb.Router.__routes__/0` (or equivalent) contains no route path matching a login/auth pattern beyond the pre-existing `/health`. |

## Risk areas

- **Constant-time compare.** `Token` verification must compare the HMAC signature with a constant-time function (e.g. `Plug.Crypto.secure_compare/2` or `:crypto.hash_equals/2`), not `==`, so S2's single-bit signature flip cannot be distinguished from a correct-length-wrong-value forgery by timing.
- **Tampering of each encoded part (S2).** Cover the account id, the expiry, and the signature independently — a scheme that concatenates fields before signing can be vulnerable to boundary-shifting attacks if delimiters are not length-prefixed or otherwise unambiguous.
- **Expiry boundary and clock injection (S2).** Test exactly at, just before, and just after the expiry instant; avoid `Process.sleep/1` for the boundary case by using an injectable clock seam if `Token` exposes one, otherwise construct an already-expired token directly.
- **Secret byte length vs character length (S1, S3).** Build the 63/64/128-byte boundary fixtures by `byte_size/1`, not by character count, since a multibyte test string can make a 64-character secret fewer than 64 bytes.
- **Env var isolation in async tests (S3, S4).** Any case that mutates `SECRET_KEY_BASE` or peer OS env must run `async: false` and restore the prior value in `on_exit`/`after`, consistent with `secret_key_base_test.exs`'s existing `unset_env_vars` handling, so parallel test processes never observe a mutated secret.
- **Plugin isolation on startup failure (S4).** Confirm the failure is scoped to the `{:plugin, :alchemy_web}` subtree under `AlchemyCore.PluginSupervisor` (per the existing crash-isolation contract in `plugin_supervisor_crash_test.exs`), not a whole-node boot abort, and that `:alchemy_telnet`/`:alchemy_accounts` never call into the secret at all.
- **No committed literal secret.** Every fixture secret must be generated at runtime (e.g. `:crypto.strong_rand_bytes/1` or a repeated byte pattern built in-test), matching `secret_key_base_test.exs`'s existing source-scan test; extend that scan's globs to cover any new file introduced by this task if it could otherwise hold a literal.

### Seed data and fixtures

No committed seed records. `Token` tests construct account ids and expiries directly as plain values (no DB row required, since `Token` only signs an id and expiry). Peer-boot tests (S4, S5) use `AlchemyCore.TestPluginStartup.with_web_peer/2`'s `env_overrides`/`omit_nested_keys`/`unset_env_vars` options to control `SECRET_KEY_BASE` per case; generate secret values at runtime with `:crypto.strong_rand_bytes/1`, never a literal.

### Accounts

None. All scenarios exercise `AlchemyAccounts.Token`, plugin startup, and `/health` directly; none require an interactive login (and AC4 confirms no login route exists to test).

### Flags and config

Configure `:alchemy_runtime, :plugins` with `[:alchemy_web]` alone for S4/S5/S7, and with `[:alchemy_accounts]` alone (no `:alchemy_web`) for S6, via the existing peer-boot helpers. No ECHO or Telnet configuration is needed. Set/unset `SECRET_KEY_BASE` per case as described above; never rely on a default value.

### Services

No Mud or Web listener needs to stay up outside the test's own isolated peer process; the peer binds the web endpoint to an OS-assigned port internally. If a scenario is run manually against a live worktree instance, resolve the assigned web port with `maestro ports` (currently `web: 25941` in this worktree) and read `WEB_PORT`/`DB_PORT` from `.env.worktree`; never hard-code a port.

### Stubs and reset

No external service stubs. Env var mutations (`SECRET_KEY_BASE`, peer OS env) are restored in each test's `on_exit`/`after` block, following `secret_key_base_test.exs`'s existing pattern. No DB sandbox is needed for `Token` tests since no row is read or written.

### Setup command

`mix compile --no-deps-check` — compiles `alchemy_accounts` and `alchemy_web` (and their peer-boot closure) once before running `mix test` in either app; idempotent on repeat runs.
