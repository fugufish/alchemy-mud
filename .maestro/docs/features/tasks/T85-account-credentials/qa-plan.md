# QA Plan: Account credentials
**Status:** Approved
**Task:** T85 Account credentials (#85)
**PRD:** GitHub issue #85@04ad524

## Scenarios

| Id | Scenario | Source | Mode | User-facing | Test |
|---|---|---|---|---|---|
| S1 | Register an unused mixed-case valid name with an 8-byte password and a 128-byte password in separate cases. Expected: each success inserts exactly one row with the lowercase canonical name and an Argon2id PHC hash with parameters `m=32768,t=2,p=1`; this is a user-approved deviation from #85's 19456 KiB target because the public argon2_elixir API accepts a power-of-two m_cost exponent. Authentication with the same name and password succeeds. | AC1 | automated | n | `apps/alchemy_accounts/test/auth_test.exs` — repository integration cases for canonical name, stored PHC parameters, row count, and authenticate success using the shared `Alchemy.Repo` sandbox. |
| S2 | Attempt registration with a name already present using different letter case, names that canonicalize to fewer than 3 or more than 20 characters or include characters outside `[a-z0-9_]`, and password lengths of 7 and 129 bytes. Include multibyte passwords whose character counts differ from their byte counts at the 8- and 128-byte boundaries. Expected: each invalid registration fails and leaves the account row count unchanged. | AC2 | automated | n | `apps/alchemy_accounts/test/auth_test.exs` — table-driven invalid-input and duplicate cases; assert no second row after each rejection. |
| S3 | For an unknown name, call both authenticate and availability check with a recognizable dummy password. Capture logs and instrument/stub the Argon2 verification boundary. Expected: each call executes `no_user_verify` before returning its failure or availability result; the dummy password is absent from all persisted fields and captured logs. | AC3 | automated | n | `apps/alchemy_accounts/test/auth_test.exs` — use `ExUnit.CaptureLog.capture_log/1`, a verification spy/stub if the Auth design exposes an injectable verifier, and a repo query of account fields. |
| S4 | Register with email omitted, then register another account with the same non-null email. Expected: the first row has `email IS NULL`; the second registration is rejected by the database unique constraint and does not create an additional row. | AC4 | automated | n | `apps/alchemy_accounts/test/auth_test.exs` — shared-repo integration cases; assert null directly and assert the duplicate email changeset/constraint error and row count. |
| S5 | Configure `:alchemy_accounts`, apply its plugin-owned migration through the shared migrator, and start the release/plugin composition without Phoenix, Telnet, or ECHO. Exercise registration and authentication through `AlchemyAccounts.Auth`. Expected: Auth persists and reads through `Alchemy.Repo`; the manifest requires no plugins; the app has no HTTP, Phoenix, Telnet, or ECHO dependency; the release includes `:alchemy_accounts` in `:load`. | AC5 | automated | n | `apps/alchemy_runtime/test/account_auth_release_test.exs` — new isolated release/migration test; pair with new `apps/alchemy_accounts/test/manifest_test.exs` and `apps/alchemy_accounts/test/dependency_graph_test.exs` following app manifest/dependency tests and `apps/alchemy_runtime/test/release_migrate_test.exs`; do not extend the shared T53 `release_smoke_test.exs` or `config/runtime.exs`. |
| S6 | Call the registration and authentication API with a peer address (including the supported absent/optional form if applicable). Expected: both calls accept and preserve/forward the supplied peer address without requiring a socket or network connection. | AC5 | automated | n | `apps/alchemy_accounts/test/auth_test.exs` — assert the API accepts a representative IPv4/IPv6 peer value and that the account operation succeeds through the repo. |
| S7 | Read the account migration and release composition after configuring `:alchemy_accounts`. Expected: the plugin migration is discoverable and applied by the shared migrator, and the release marks the app as `:load` so the API is available at runtime. | AC5 | automated | n | `apps/alchemy_runtime/test/account_auth_release_test.exs` — assert migration owner/version in migrator status and release application mode; use an isolated release fixture/path consistent with `release_migrate_test.exs`. |

## Risk areas

- **Argon2 PHC assertions (S1).** Parse the PHC format rather than relying on a full generated hash value, since salt and digest are random. Verify algorithm and the three encoded parameters exactly.
  The approved parameters `m=32768,t=2,p=1` deviate from #85's 19456 KiB target because the public argon2_elixir API accepts a power-of-two m_cost exponent.
- **Password byte boundaries (S2).** Construct fixtures by byte size, not character count; ensure the chosen multibyte strings land exactly at 8 and 128 bytes, and include 7/129-byte values. Never put fixture passwords in logs or failure messages.
- **Unknown-user timing proof (S3).** Wall-clock timing is noisy and does not prove call ordering. Prefer an injected verifier spy or a deterministic stub that records `no_user_verify` before observing the API result; if the production API has no seam, expose a narrow test seam rather than adding a timing threshold.
- **Database uniqueness (S4).** Confirm the email index is partial for non-null values and that duplicate email rejection is surfaced by the database constraint, not only application prevalidation.
- **Runtime isolation (S5, S7).** Release composition and migrations depend on configured plugin manifests and the shared migrator. Keep release build artifacts separate from other smoke tests and use a new runtime test file due to concurrent T53 edits to `config/runtime.exs` and `release_smoke_test.exs`.
- **Dependency boundary (S5).** Assert both direct dependencies and the compiled/reachable application graph so a transitive Phoenix/Telnet/ECHO dependency cannot slip in.
- **Peer address API (S6).** The address is for later throttle integration; avoid asserting throttle behavior or a network transport that is outside T85.

### Seed data and fixtures

No committed seed records are required. Auth integration tests should create uniquely named account fixtures through the API inside the shared `Alchemy.Repo` SQL sandbox and roll them back with each test. For release/migrator coverage, use the account app's own migration and a fresh or resettable test database; do not depend on pre-existing account rows.

### Accounts

None. All scenarios exercise the API directly and require no interactive login.

### Flags and config

Use the configured runtime plugin list with `:alchemy_accounts` enabled for release composition scenarios. No ECHO, Phoenix, web, or Telnet configuration should be needed. Read database settings from the worktree environment; do not add a default DB port. Set the test environment to use the SQL sandbox for Auth tests.

### Services

Postgres is required for shared-repo and migration scenarios. Resolve the worktree DB port with `maestro ports` and read `DB_PORT` from `.env.worktree` (currently assigned by the worktree); never hard-code a port. No Mud or Web listener is needed.

### Stubs and reset

No external service stubs. Reset account rows through the test SQL sandbox/rollback after each case. Reset the release migration database before and after release scenarios using the existing isolated test database convention. Stub only the password verifier boundary in the unknown-name ordering case, if the Auth API provides that seam; do not replace repo integration in the other cases.

### Setup command

`set -a; . ./.env.worktree; set +a; mix alchemy.migrate` — applies configured core and plugin migrations idempotently using the shared migrator.
