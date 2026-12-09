# Plan: Account credentials
**Status:** Approved
**Task:** T85 Account credentials (#85)
**PRD:** none. The source of truth is issue #85 and issue #17 (sections 1, 5 and 7). The QA plan is `qa-plan.md`@`1e517ce`.

## Global constraints

Sources: issue #85 (scope and AC1–AC5), issue #17 sections 1, 5 and 7, and the approved `qa-plan.md`@`1e517ce` (S1–S7, all automated; amended so S1 reads m_cost 32768). There is no PRD, architecture or UX document. Task 1 alone writes the failing tests for all seven scenarios. Later tasks may add assertions, but they must not weaken those tests.

**Not user-facing.** Every scenario calls the API or the release directly. No seed data, seeded accounts, credentials, throwaway test accounts, flags, external stubs or sign-off step are needed. Tests create their own accounts through `AlchemyAccounts.Auth` inside the `Alchemy.Repo` SQL sandbox, and the sandbox rolls them back.

### Coordination with T53 (sibling task, in flight)

- T53 owns `config/runtime.exs`, the README sections on `ALCHEMY_PLUGINS` and `WEB_PORT`, and `apps/alchemy_runtime/test/release_smoke_test.exs`. T85 must not edit any of them.
- T53 also adds `inets: :load` to the `alchemy` release list in the root `mix.exs`. T85 adds `alchemy_accounts: :load` to the same list. Expect a one-line merge conflict, and keep both entries.
- T85 does **not** add `:alchemy_accounts` to the default `config :alchemy_runtime, :plugins, [:alchemy_telnet]` in `config/config.exs`. `release_smoke_test.exs` asserts `plugins == [:alchemy_telnet]`. Tests and the release eval set the plugin list themselves. See the Decisions section.

### Environment and commands

- Ports come from `.env.worktree` (`DB_PORT`, and `MUD_PORT`/`WEB_PORT` because `config/runtime.exs` requires them). Never hard-code a port or add a default.
- Setup: `set -a; . ./.env.worktree; set +a; mix alchemy.migrate`. This is idempotent. With the default plugin list it does not apply the accounts migration, which is expected: the test helper and the release eval apply it.
- Test command: `set -a; . ./.env.worktree; set +a; mix test`. For a targeted run, use `mix test apps/alchemy_accounts/test` or `mix test apps/alchemy_runtime/test/account_auth_release_test.exs`.
- Adding `argon2_elixir` needs `mix deps.get` (network access to hex.pm) and compiles a C NIF with `elixir_make`, which needs `gcc` and `make`. Both are present at `/usr/bin`. Task 1 adds the dependency and commits the resulting `mix.lock` change. Later tasks do not touch `mix.lock`.

### Verified project facts (worktree at `ce1e85e`)

- Plugin template: `apps/alchemy_calendar/mix.exs` uses the umbrella child keys (`build_path`, `config_path`, `deps_path`, `lockfile`), `elixir: "~> 1.20"`, and `elixirc_paths` adds `test/support` in `:test`. Its application has `env: [plugin_manifest: Module]` and no `mod:`, and its deps are `{:alchemy_core, in_umbrella: true}` and `{:ecto_sql, "~> 3.15"}`.
- `apps/alchemy_calendar/test/test_helper.exs` calls `Alchemy.TestSupport.setup_database!([app])` through `Module.concat`. If the manifest is missing (`{:plugin_load, _}`), it falls back to `Sandbox.mode(Alchemy.Repo, :manual)` with a warning. `setup_database!` runs `AlchemyCore.Migrator.up/3` for the app and then sets the sandbox to `:manual`.
- `AlchemyCore.Migrator` uses `priv/repo/migrations` when `Manifest.migrations` is `nil`. Migration status rows carry `owner` = the manifest id (calendar reports `owner: :calendar`).
- `Alchemy.Release.migrate/0` and `migrations/0` read `Migrator.configured_plugins()` (`:alchemy_runtime, :plugins`) and run inside `Ecto.Migrator.with_repo/2`. `apps/alchemy_runtime/test/release_migrate_test.exs` and `apps/alchemy_calendar/test/release_test.exs` show the release-eval pattern: recreate an isolated database, run `mix release <name> --overwrite` with `MIX_ENV=prod`, then `bin/<name> eval` and decode a Base64 term printed after a marker.
- `apps/alchemy_core/test/release_applications_test.exs` reads `_build/prod/rel/alchemy/releases/0.1.0/alchemy.rel` to get application modes.
- `apps/alchemy_core/test/dependency_graph_test.exs` walks compiled `.app` files (`applications`, `included_applications`, `optional_applications`) and `Mix.Project.deps_tree/0`.
- Core migrations use `:uuid` primary keys (`create table(..., primary_key: false)` with `add(:id, :uuid, primary_key: true, null: false)`) and `:timestamptz` or `:utc_datetime_usec` times. The latest plugin migration version is calendar's `20261207004600`.
- `:telemetry` (`~> 1.3`) is already a core dependency.
- `argon2_elixir` (I read the source of 4.1.3 and of 5.0.0, the latest): `:m_cost` is a **log2 exponent**, because `c_src/argon2_nif.c` computes `m_cost = 1U << m`. The defaults are `t_cost` 3, `m_cost` 16 and `parallelism` 4. They are read from `Application.get_env(:argon2_elixir, ...)` unless passed as opts. `Argon2.no_user_verify(opts)` hashes `""` with `opts` and returns `false`. Version 5.0.0 depends only on `elixir_make ~> 0.6` (no `comeonin`).

### Decisions

#### Hash parameters: Argon2id, t_cost 2, m_cost exponent 15 (PHC `m=32768`), parallelism 1 — **deviates from #85/#17, confirmed by the controller**
Issues #85 and #17 ask for `m_cost` 19456 KiB (19 MiB). `argon2_elixir` cannot produce that value, because its `m_cost` is a power-of-two exponent. The controller chose option A on 2026-12-09: exponent 15, which is 32768 KiB (32 MiB) and stronger than the issue's figure. The cost is about 32 MiB of memory per concurrent hash. The QA plan's S1 was amended to 32768 and re-approved (`1e517ce`), and the deviation is recorded in a comment on #85. The PHC string then reads `$argon2id$v=19$m=32768,t=2,p=1$...`. The parameters live in one module attribute in `AlchemyAccounts.Hasher.Argon2`. They are passed explicitly to `Argon2.hash_pwd_salt/2` and `Argon2.no_user_verify/1`. `Argon2.verify_pass/2` takes no opts, because it reads the parameters from the stored PHC string. Application env is never read, so test or runtime config cannot weaken them. S1 asserts `m=32768,t=2,p=1`.
Rejected: exponent 14 with t_cost 3, which changes both parameters from the issue. Calling the private `Argon2.Base.hash_nif` with a raw `m_cost`, which depends on an undocumented API. Another library, because none that is maintained gives an exact `m_cost`.

#### Verifier seam: a `hasher` behaviour, injectable per call through `opts`
`AlchemyAccounts.Hasher` is a behaviour with three callbacks: `hash(password) :: String.t()`, `verify(password, hash) :: boolean()` and `no_user_verify() :: false`. The default implementation is `AlchemyAccounts.Hasher.Argon2`. Every `Auth` function takes `opts \\ []` and reads `Keyword.get(opts, :hasher, AlchemyAccounts.Hasher.Argon2)`. In S3, a spy hasher in `test/support` delegates to the real hasher and sends `{:hasher_called, fun}` to the caller. Because `Auth` is synchronous in the caller's process, a received `{:hasher_called, :no_user_verify}` proves the call happened before the API returned. This is ordering proof with no timing threshold. Because the option is per call, the hasher tests can stay `async: true`. Only the S3 log-capture module is `async: false`, because it changes the global Logger level.
Rejected: a hasher module in application env, which is global and forces `async: false`. Wall-clock timing assertions, which are noisy and do not prove ordering. Mocking `Argon2` itself, which would add a mocking dependency.

#### Peer address is forwarded as telemetry metadata
`peer` is `:inet.ip_address() | nil`. The 4-tuple and 8-tuple forms are accepted, as is `nil` for "unknown". Each public `Auth` function first calls a private `validate_peer!/1` whose only argument is the peer. Any other value raises `FunctionClauseError` from that helper. Its `args` therefore hold only the peer, and a crash report cannot print the password. Public function heads carry no guards on `peer`. `Auth` does not use the peer for decisions. It emits `:telemetry.execute([:alchemy_accounts, :auth, op], %{}, %{peer: peer, outcome: outcome})`, where `op` is `:register | :authenticate | :availability` and `outcome` is an atom such as `:ok`, `:invalid_credentials`, `:name_taken`, `:available` or `:taken`. The later throttle (issue #17) attaches to these events. Metadata never contains a password or hash. S6 attaches a handler and asserts the peer comes through unchanged.
Rejected: storing the peer on the account row, which is out of scope and makes the peer persistent personal data. Accepting a socket, which would break the "no sockets" boundary. Dropping the argument, which AC5 and issue #17 do not allow.

#### Uniqueness is enforced by the database, and changesets map constraint errors
The name and email unique indexes are the authority. `Ecto.Changeset.unique_constraint/3` maps them to `{:error, :name_taken}` and `{:error, :email_taken}`. There is no `unsafe_validate_unique` pre-query, so the S4 rejection comes from the constraint, and concurrent registrations stay correct.
Rejected: a SELECT-before-insert check, which races and would not prove the constraint.

#### Do not add `:alchemy_accounts` to the default plugin list
The default list stays `[:alchemy_telnet]`. The T53-owned smoke test asserts it, and enabling accounts by default belongs with the session child feature that needs it (issue #17 section 7). AC5 says "configured plugin list", and the tests configure it explicitly with `Application.put_env` in the release eval and `setup_database!([:alchemy_accounts])` in the app tests.
Rejected: editing `config/config.exs`, which breaks `release_smoke_test.exs` (T53-owned), adds a migration requirement to every dev boot, and expands the change surface.

### Package and interfaces

App `apps/alchemy_accounts`, OTP app `:alchemy_accounts`, no `mod:`, and no processes.

`mix.exs` deps: `{:alchemy_core, in_umbrella: true}`, `{:ecto_sql, "~> 3.15"}`, `{:argon2_elixir, "~> 5.0"}`, `{:telemetry, "~> 1.3"}`. Nothing else. No Phoenix, Plug, Bandit, `alchemy_web`, `alchemy_telnet`, `alchemy_echo` or `alchemy_runtime`. The application is `[extra_applications: [:logger], env: [plugin_manifest: AlchemyAccounts.Manifest]]`.

`AlchemyAccounts.Manifest`: `id: :accounts`, `version: "0.1.0"`, `contract_version: Alchemy.Plugin.contract_version()`, `requires: []`, no registrations, no children, `migrations: nil`.

Migration `priv/repo/migrations/20261209008500_create_accounts.exs`:
- `create table(:accounts, primary_key: false)`: `id :uuid` primary key not null, `name :text` not null, `email :text` null, `password_hash :text` not null, `inserted_at :utc_datetime_usec` not null (`timestamps(type: :utc_datetime_usec, updated_at: false)`).
- `unique_index(:accounts, [:name], name: :accounts_name_index)`.
- `unique_index(:accounts, [:email], name: :accounts_email_index, where: "email IS NOT NULL")`.
- `constraint(:accounts, :accounts_name_format, check: "name ~ '^[a-z0-9_]{3,20}$'")`, which backs up the changeset.
- Only `accounts`. `account_characters` from issue #17 belongs to a later child feature.

`AlchemyAccounts.Account` is an Ecto schema: `@primary_key {:id, :binary_id, autogenerate: true}`, fields `name`, `email`, `password_hash`, `inserted_at`, and a virtual `password` with `redact: true`. It exposes `registration_changeset(account, attrs)`, which casts and validates `password` before hashing, and so is the one place a changeset holds plaintext. `inspect/1` shows that change as `**redacted**`. Changesets never keep `:password` in `changes` after hashing.

`AlchemyAccounts.Auth` uses `Alchemy.Repo` directly:

```elixir
@type peer :: :inet.ip_address() | nil
@spec register(%{required(:name) => String.t(), required(:password) => binary(), optional(:email) => String.t() | nil}, peer, keyword()) ::
        {:ok, Account.t()} | {:error, :invalid_name | :invalid_password | :invalid_email | :name_taken | :email_taken}
@spec authenticate(String.t(), binary(), peer, keyword()) :: {:ok, Account.t()} | {:error, :invalid_credentials}
@spec availability(String.t(), peer, keyword()) :: :available | :taken | {:error, :invalid_name}
@spec canonical_name(String.t()) :: {:ok, String.t()} | :error
```

Rules:
- **Canonical name.** Apply `String.downcase/1` with no trimming. The result must match `~r/\A[a-z0-9_]{3,20}\z/`. Non-ASCII letters fail.
- **Password.** Must be a binary with `byte_size` in 8..128. Bytes are counted, not characters.
- **Email.** Optional. `nil` and absent both store NULL. When present it must be a binary of 3–254 bytes with exactly one `@`. It is stored as given and is not a login key.
- **`register`.** Validate name, password and email. Then `hasher.hash/1`, insert, and map constraint errors. Returns the account with `password: nil`.
- **`authenticate`.** Do the lookup by canonical name. Run `hasher.no_user_verify/0` and return `{:error, :invalid_credentials}` in three cases: the name is invalid, the password is outside 8..128 bytes, or no row exists. Otherwise return `{:ok, account}` or `{:error, :invalid_credentials}` from `hasher.verify/2`.
- **`availability`.** An invalid name returns `{:error, :invalid_name}` without hashing. An existing name returns `:taken`. An unknown valid name calls `hasher.no_user_verify/0` and then returns `:available`.
- **Logging.** `Auth` and the hasher write no log lines that contain the password. `inspect` of an `Account` or changeset hides `password` through `redact: true`. Repo query params contain only the hash.

### Invariants

- No plaintext password is persisted, logged, put in telemetry metadata or kept in returned structs.
- Each successful `register/3` inserts exactly one row. Each rejected one inserts none.
- An unknown or invalid-name `authenticate` always runs `no_user_verify` before returning. An `availability` call that returns `:available` always runs it first.
- `:alchemy_accounts` reaches no Phoenix, Plug, Bandit, web, telnet, ECHO or runtime application.

## Waves

Four waves:

1. Task 1 scaffolds the app and writes the failing tests for S1–S7.
2. Task 2 adds the manifest, the migration and the release entry.
3. Task 3 implements the hasher, the schema and `Auth`.
4. Task 4 writes the app README.

Each task depends on the one before it: Task 3's tests need Task 2's table, and Task 4 documents Task 3's final API.

### Task 1. Scaffold `apps/alchemy_accounts` and write failing tests for S1–S7
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_accounts/mix.exs, apps/alchemy_accounts/.formatter.exs, apps/alchemy_accounts/test/test_helper.exs, apps/alchemy_accounts/test/support/spy_hasher.ex, apps/alchemy_accounts/test/support/account_fixtures.ex, apps/alchemy_accounts/test/auth_test.exs, apps/alchemy_accounts/test/auth_logging_test.exs, apps/alchemy_accounts/test/migration_test.exs, apps/alchemy_accounts/test/manifest_test.exs, apps/alchemy_accounts/test/dependency_graph_test.exs, apps/alchemy_runtime/test/account_auth_release_test.exs, mix.lock
**Covers:** S1, S2, S3, S4, S5, S6, S7

Create `mix.exs` exactly as in "Package and interfaces", plus `.formatter.exs` (`import_deps: [:ecto, :ecto_sql]`, `inputs` for lib, test and priv). Run `mix deps.get`, which needs hex.pm, and commit only the `mix.lock` lines it adds (`argon2_elixir`, `elixir_make`). Add no modules under `lib/` and no migration. Tests reach `AlchemyAccounts.Auth`, `.Manifest`, `.Account` and `.Hasher.Argon2` through `Module.concat` and `apply/3`, so `MIX_ENV=test mix compile --warnings-as-errors` passes and every test fails at runtime. Copy `test_helper.exs` from calendar with `[:alchemy_accounts]`, including the `{:plugin_load, _}` fallback.

`test/support/spy_hasher.ex` defines `AlchemyAccounts.SpyHasher`, with no `@behaviour` so it compiles before `lib` exists. `hash/1`, `verify/2` and `no_user_verify/0` each send `{:hasher_called, name}` to `self()`, then delegate to `Module.concat([AlchemyAccounts, Hasher, Argon2])`. `test/support/account_fixtures.ex` provides `unique_name/0`, which returns something like `"t" <> 8 random lowercase alphanumerics`, and `bytes_password(n)` helpers. Passwords are made by byte count: `String.duplicate("é", 4)` is 8 bytes, `String.duplicate("é", 3) <> "a"` is 7 bytes, `String.duplicate("é", 64)` is 128 bytes, and `String.duplicate("é", 64) <> "a"` is 129 bytes. Use ASCII `String.duplicate("a", n)` for the other cases. No test prints a fixture password in a failure message (use `assert match?`, not `assert x == password`, where the password would print).

App tests check out the sandbox in `setup` (`Ecto.Adapters.SQL.Sandbox.checkout(Alchemy.Repo)`) and use `async: true` except where noted. The peer is `{127, 0, 0, 1}` unless the scenario says otherwise. Row counts use `Alchemy.Repo.query!("SELECT count(*) FROM accounts")`.

| Id | Assertions |
|---|---|
| S1 | `auth_test.exs`. Two cases, one with an 8-byte password (`"pässwd1"` — check `byte_size == 8`) and one with a 128-byte password. `register(%{name: "Mixed_Case1", password: pw}, peer)` returns `{:ok, account}` with `account.name == "mixed_case1"` and `account.password == nil`. The count goes from 0 to 1. A raw `SELECT name, password_hash FROM accounts` returns the lowercase name and a hash. Split the hash on `$`: the parts are `["", "argon2id", "v=19", params, salt, digest]`, and `params == "m=32768,t=2,p=1"` (as in the amended S1 at `1e517ce`). Then `authenticate("MIXED_CASE1", pw, peer)` returns `{:ok, %{id: ^id}}`, and the wrong password returns `{:error, :invalid_credentials}`. |
| S2 | `auth_test.exs`, table-driven. Register a base account `"dup_name"`. Each of these returns its error and leaves the count unchanged: `"DUP_NAME"` gives `:name_taken`; `"ab"`, a 21-character name, `"bad-name"`, `"bad name"`, `"náme"` and `""` give `:invalid_name`; 7-byte ASCII, 129-byte ASCII, the 7-byte multibyte password and the 129-byte multibyte password give `:invalid_password`. Positive boundary controls: `"abc"`, a 20-character name, and the 8-byte and 128-byte multibyte passwords register successfully, each adding exactly one row. |
| S3 | **Ordering**, in `auth_test.exs` (`async: true`). `dummy = "Canary-Pw-" <> unique` (ASCII, within limits). `authenticate("nobody_" <> suffix, dummy, peer, hasher: SpyHasher)` returns `{:error, :invalid_credentials}`, and then `assert_received {:hasher_called, :no_user_verify}`. `availability(unknown, peer, hasher: SpyHasher)` returns `:available`, and then `assert_received {:hasher_called, :no_user_verify}`. Also: an invalid-format name with `authenticate` still sends `:no_user_verify`; a known name with a wrong password sends `{:hasher_called, :verify}` and **not** `:no_user_verify`; `availability` of a taken name returns `:taken`. Refute that any `accounts` row has a text field (`name`, `email`, `password_hash`) containing `dummy` (`SELECT count(*) ... WHERE name = $1 OR email = $1 OR password_hash LIKE '%' \|\| $1 \|\| '%'` is 0). Refute that `inspect(account)` contains the registered password. Build `Account.registration_changeset(%Account{}, %{name: ..., password: pw})` through `Module.concat`, assert `inspect(changeset)` contains `**redacted**`, and refute that it contains `pw`. **Logs**, in a separate `auth_logging_test.exs` (`async: false`, because the level is global). `Logger.put_process_level/2` cannot go below the primary level, so `setup` saves `Logger.level()`, calls `Logger.configure(level: :debug)`, and restores the saved level in `on_exit`. Inside `capture_log([level: :debug], fn -> ... end)`, register one real account, then call `authenticate` with the unknown name and `dummy`, and `availability` with the unknown name. The capture must **contain** non-secret markers, which proves the capture is not empty: Ecto's debug query text (`FROM "accounts"` and `INSERT INTO "accounts"`) and the canonical unknown name (logged as a query param). It must **not** contain `dummy` or the registered password. |
| S4 | `auth_test.exs`. Register without `:email`, and register with `email: nil`. Both rows have `email IS NULL` (raw query). Register `email: "a@example.test"`. A second account with the same email returns `{:error, :email_taken}` and the count is unchanged. Two accounts with NULL email coexist. `migration_test.exs`: `pg_indexes.indexdef` for `accounts_email_index` contains `UNIQUE`, `(email)` and `WHERE (email IS NOT NULL)`. `accounts_name_index` is `UNIQUE` on `(name)`. To prove the database enforces it, insert two rows with the same email using raw `Alchemy.Repo.query!` (bypassing the changeset), so this case does not need `Auth`. Run the second insert as `Alchemy.Repo.transaction(fn -> Alchemy.Repo.query!(...) end)`. Use `query!`, not `query`: `query/4` returns `{:error, _}`, which would let the transaction commit a savepoint on an aborted transaction and leave the sandbox unusable. With `query!` the exception propagates, the savepoint rolls back and the sandbox connection stays usable. Wrap the call in `assert_raise Postgrex.Error` (or rescue) and match the error against `%Postgrex.Error{postgres: %{constraint: "accounts_email_index"}}`. Only then assert the count is still 1. |
| S5 | `manifest_test.exs` (`async: false`). `PluginLoader.load([:alchemy_accounts])` returns `{:ok, snap}` with `snap.ids == [:accounts]`, no registrations and `children == [%{id: :accounts, specs: []}]`. The manifest has `id: :accounts`, `version: "0.1.0"`, the current `contract_version`, `requires: []` and `migrations: nil`. `Application.spec(:alchemy_accounts, :mod) == []`. No registered process starts with `Elixir.AlchemyAccounts`. `dependency_graph_test.exs`, adapted from core's: forbidden = `[:phoenix, :phoenix_pubsub, :phoenix_template, :plug, :bandit, :websock_adapter, :alchemy_web, :alchemy_telnet, :alchemy_echo, :alchemy_runtime]`. Assert none are in the compiled `.app` closure of `:alchemy_accounts` or in `Mix.Project.deps_tree/0`. `dependency_graph_test.exs` is expected to **pass already in Task 1**, because `mix.exs` exists and fixes the dependency graph. It is a regression guard, not a failing test. Release half: see the S7 row. |
| S6 | `auth_test.exs`. Attach a telemetry handler (unique id, detached `on_exit`) for `[:alchemy_accounts, :auth, :register \| :authenticate \| :availability]` that sends `{:auth_event, event, metadata}` to the test pid. `register` with IPv4 `{203, 0, 113, 7}` succeeds, and the event metadata has `peer: {203, 0, 113, 7}` and `outcome: :ok`. `authenticate` with IPv6 `{0x2001, 0xdb8, 0, 0, 0, 0, 0, 1}` succeeds with that peer in metadata. `availability` with `nil` works and has `peer: nil`. No metadata value equals or contains the password. Passing `"10.0.0.1"` (a string) to `authenticate` raises `FunctionClauseError`. Rescue it and assert two things: `exception.function == :validate_peer!`, and neither `inspect(exception.args)` nor `Exception.format(:error, exception, __STACKTRACE__)` contains the password. No socket is opened. |
| S7 | `apps/alchemy_runtime/test/account_auth_release_test.exs` (`async: false`, `@moduletag timeout: 300_000`). Use the calendar `release_test.exs` structure with database `alchemy_accounts_release`, `RELEASE_NODE` `alchemy_accounts_release_<DB_PORT>`, and `DB_PORT`, `MUD_PORT` and `WEB_PORT` read from the environment (assert each is set, no defaults). Build `mix release alchemy --overwrite` with `MIX_ENV=prod`. Read `_build/prod/rel/alchemy/releases/0.1.0/alchemy.rel` and assert the `:alchemy_accounts` mode is `:load`. `bin/alchemy eval` with this expression: `Application.load(:alchemy_runtime)`; `put_env(:alchemy_runtime, :plugins, [:alchemy_accounts])`; then `Alchemy.Release.migrate()` **inside the same rescue/catch wrapper described below**, stored in the result map as `migrate: {:ok, _}` or `{:error, {:raised, module}}`. At Task 1 the app is not in the release and has no manifest, so `PluginLoader.load` fails and `migrate/0` raises (`apps/alchemy_core/lib/alchemy/release.ex:31`); unwrapped, that would end the eval before the marker. Then `Application.ensure_all_started(:telemetry)` and `Ecto.Migrator.with_repo(Alchemy.Repo, fn _ -> ... end)`, which runs `register`, `authenticate` with the right and the wrong password, and `availability`, all through `Module.concat`, which is safe in the eval. **The eval must always print its marker.** Wrap each `Auth` call in `try ... rescue e -> {:error, {:raised, e.__struct__}} catch kind, _ -> {:error, {:caught, kind}} end`, so a missing `AlchemyAccounts.Auth` (before Task 3) becomes `{:error, _}` in the result map and does not crash the eval. Never capture the exception message, which could carry arguments. Wrap the loader, sources and migration-status collection the same way. Collect `PluginLoader.load(plugins)`, `Migrator.sources(plugins)`, `Alchemy.Release.migrations()`, `Application.started_applications()`, `Application.spec(:alchemy_accounts, :applications)` and the four `Auth` results, then always print `ACCOUNTS:<base64>`. Split the assertions into separate `test` blocks sharing a `setup_all` that builds and evals once. (1) **Release mode**: `alchemy.rel` has `:alchemy_accounts` as `:load`. (2) **Migration**: `result.migrate` matches `{:ok, _}`; the loader has `:accounts` in its ids; the `:accounts` source path matches `~r{_build/prod/rel/alchemy/lib/alchemy_accounts-[^/]+/priv/repo/migrations\z}`; the status contains the core baseline `20261204000000` with status `:up` and `%{version: 20261209008500, owner: :accounts, status: :up}`; via Postgrex on the isolated database, `to_regclass('accounts')` is `"accounts"`. (3) **Boundary**: neither the started apps nor the spec include `:phoenix`, `:bandit`, `:plug`, `:alchemy_web`, `:alchemy_telnet` or `:alchemy_echo`. (4) **Auth through the shared repo**: register returns `{:ok, _}`, authenticate returns `{:ok, _}` and then `{:error, :invalid_credentials}`, and availability returns `:taken`. At Task 1, test (2) fails on `migrate: {:error, {:raised, _}}` and the loader and status fields, but the marker is still printed and `setup_all` succeeds. From Task 2 on, `migrate/0` succeeds. Tests (1)–(3) pass after Task 2. Test (4) fails until Task 3 because its fields are `{:error, {:raised, UndefinedFunctionError}}`. Do not edit `release_smoke_test.exs` or `config/runtime.exs`. |

Finish with these checks:
- `MIX_ENV=test mix compile --warnings-as-errors` passes.
- `set -a; . ./.env.worktree; set +a; mix test apps/alchemy_accounts/test` runs, and every new test fails because a module or the table is missing, not because of a compile error. The one exception is `dependency_graph_test.exs`, which passes already (see the S5 row).
- `mix test apps/alchemy_runtime/test/account_auth_release_test.exs` prints the `ACCOUNTS:` marker. The release-mode, migration and Auth tests fail. The boundary test may already pass.

Do not edit `apps/alchemy_core`, `config/`, the root `mix.exs`, or any existing test.

### Task 2. Manifest, accounts migration and release registration
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** Task 1
**Files:** apps/alchemy_accounts/lib/alchemy_accounts.ex, apps/alchemy_accounts/lib/alchemy_accounts/manifest.ex, apps/alchemy_accounts/priv/repo/migrations/20261209008500_create_accounts.exs, mix.exs
**Covers:** S5, S7

- Add `AlchemyAccounts` (a moduledoc only, describing the plugin boundary) and `AlchemyAccounts.Manifest` as specified.
- Add the migration with exactly the columns, indexes and check constraint in "Package and interfaces". It must use `change/0` so it can be rolled back.
- In the root `mix.exs`, add `alchemy_accounts: :load` to `releases()[:alchemy][:applications]` after `alchemy_calendar: :load`. Do not change `alchemy_plugin_fixture`. If T53 has already merged `inets: :load`, keep both entries.

Verify:
- `mix test apps/alchemy_accounts/test/manifest_test.exs apps/alchemy_accounts/test/dependency_graph_test.exs apps/alchemy_accounts/test/migration_test.exs` passes in full, including the raw duplicate-email unique-index case.
- `mix test apps/alchemy_core/test/release_applications_test.exs` still passes.
- In `account_auth_release_test.exs`, the release-mode, migration and boundary tests pass. Only the Auth test fails, with `{:error, {:raised, UndefinedFunctionError}}` fields.

### Task 3. Hasher, account schema and `AlchemyAccounts.Auth`
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** Task 2
**Files:** apps/alchemy_accounts/lib/alchemy_accounts/hasher.ex, apps/alchemy_accounts/lib/alchemy_accounts/hasher/argon2.ex, apps/alchemy_accounts/lib/alchemy_accounts/account.ex, apps/alchemy_accounts/lib/alchemy_accounts/auth.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7

- Implement the behaviour, the Argon2 hasher, the schema and `Auth` as specified in "Package and interfaces" and the Decisions section.
- The hasher's `@opts` is `[t_cost: 2, m_cost: 15, parallelism: 1, argon2_type: 2]`. Pass it only to `Argon2.hash_pwd_salt/2` and `Argon2.no_user_verify/1`. Call `Argon2.verify_pass/2` with just the password and the stored hash. It takes no opts and reads the parameters from the PHC string.
- Each public `Auth` function calls the private `validate_peer!/1` first. That helper is the only function that pattern-matches the peer, so a `FunctionClauseError` never holds the password.
- `Account.registration_changeset/2` is public: S3 inspects it before hashing.
- Map `unique_constraint(:name, name: :accounts_name_index)` to `:name_taken` and `unique_constraint(:email, name: :accounts_email_index)` to `:email_taken`. Also add `check_constraint(:name, name: :accounts_name_format)`.
- Emit the telemetry events after the outcome is known and before returning.
- Do not add `Logger` calls that interpolate attrs, changesets or passwords.

Verify: `set -a; . ./.env.worktree; set +a; mix test` passes for the whole umbrella, including `apps/alchemy_runtime/test/account_auth_release_test.exs` and the unchanged `release_smoke_test.exs`. Then run `mix format --check-formatted` and `MIX_ENV=test mix compile --warnings-as-errors`.

### Task 4. Document the accounts plugin
**Role:** tech-writer
**Tier:** pool
**Wave:** 4
**Depends on:** Task 3
**Files:** apps/alchemy_accounts/README.md
**Covers:** none — documentation only; no scenario depends on it

Write a short app README covering these points:
- What the plugin owns: the `accounts` table and the credentials API.
- How to enable it: add `:alchemy_accounts` to `:alchemy_runtime, :plugins`, then run `mix alchemy.migrate` (or `Alchemy.Release.migrate/0` in a release).
- The `Auth` functions and their return values.
- The name, password and email rules.
- The hash parameters, and why `m_cost` is an exponent.
- The `no_user_verify` guarantee.
- The peer-address telemetry events, for the future throttle.
- That the plugin has no web, telnet or ECHO dependency.

Do not edit the root `README.md`, whose `ALCHEMY_PLUGINS` and `WEB_PORT` sections belong to T53. No tests change.

## Risks

- **Release build time and shared `_build/prod/rel/alchemy`.** S7 rebuilds the same release path that calendar's `release_test.exs`, `release_applications_test.exs` and the T53 smoke test use. Umbrella `mix test` runs apps one after another, so they do not collide, but the full suite gains one more release build of about 1–2 minutes. The isolated database name and node name avoid DB and node clashes with concurrent worktrees.
- **NIF build.** `argon2_elixir` compiles C in both test and prod. A missing toolchain on CI or another machine fails Task 1 at `deps.compile`. `gcc` and `make` are verified locally only.
- **Hash cost in tests.** Each real hash at 32 MiB with t=2 takes tens of milliseconds. S1–S4 run about 15 hashes, which is acceptable. Do not lower the parameters for tests, because S1 asserts them.
- **Merge with T53.** A one-line conflict in the root `mix.exs` release list is expected. T85 touches no other T53 file.
- **Logger level.** `Logger.put_process_level/2` cannot lower the effective level below the primary level, so a capture could be empty and the S3 refutations would pass trivially. `auth_logging_test.exs` therefore runs `async: false`, sets `Logger.configure(level: :debug)` and restores it in `on_exit`. It also asserts the capture contains non-secret markers (the query text and the canonical name), so an empty capture fails the test.
- **Release eval before Task 3.** Without rescue, a missing `AlchemyAccounts.Auth` would crash the eval before it printed the marker, hiding the release-mode and migration results. `Alchemy.Release.migrate/0` also raises at Task 1, because there is no manifest yet. S7 rescues `migrate/0` and each `Auth` call into the result map and always prints `ACCOUNTS:`.
