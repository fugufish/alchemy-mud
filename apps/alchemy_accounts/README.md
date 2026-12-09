# Alchemy Accounts

`alchemy_accounts` owns the `accounts` table and the `AlchemyAccounts.Auth`
credentials API. It starts no processes and has no web, telnet, or ECHO
dependency.

## Enable and migrate

Add the plugin to the runtime configuration:

```elixir
config :alchemy_runtime, :plugins, [:alchemy_accounts, :alchemy_telnet]
```

Migrations do not run at boot. In development, run:

```sh
mix alchemy.migrate
```

For a release, run `Alchemy.Release.migrate/0` after configuring the plugin
list and before starting the release.

## Credentials API

Pass a peer IP address (IPv4 or IPv6 tuple), or `nil` when it is unknown, to
each function. The optional final keyword list can select a test hasher; the
default is the fixed Argon2id implementation.

- `register(attrs, peer, opts \\ [])` accepts `name`, `password`, and optional
  `email`. It returns `{:ok, account}` or `{:error, reason}` where `reason` is
  `:invalid_name`, `:invalid_password`, `:invalid_email`, `:name_taken`, or
  `:email_taken`. The returned account has `password: nil`.
- `authenticate(name, password, peer, opts \\ [])` returns
  `{:ok, account}` or `{:error, :invalid_credentials}`. Invalid names,
  invalid-length passwords, unknown accounts, and wrong passwords all return
  the same error.
- `availability(name, peer, opts \\ [])` returns `:available`, `:taken`, or
  `{:error, :invalid_name}`.
- `canonical_name(name)` checks and downcases without trimming and returns
  `{:ok, canonical_name}` or `:error`.

Names must contain 3–20 ASCII letters, digits, or underscores, with no
trimming, and are then downcased. Any non-ASCII character is rejected, even
one that downcases to ASCII (such as U+212A KELVIN SIGN). Passwords must be 8–128 bytes; the limit
counts bytes, not characters. Email is optional (`nil` and an omitted value
both store SQL `NULL`). A supplied email must be 3–254 bytes with exactly one
`@`; it is stored as given and is not used to log in.

Passwords are hashed with Argon2id using `t_cost: 2`, `m_cost: 15`, and
`parallelism: 1`. In `argon2_elixir`, `m_cost` is a base-2 exponent, so 15
selects 32,768 KiB (32 MiB). This differs from issue #85's 19,456 KiB request,
which cannot be represented by that exponent parameter; the selected value
and deviation are recorded on the issue.

`authenticate/4` calls `no_user_verify` for invalid names, passwords outside
the byte limits, and unknown names before returning `:invalid_credentials`.
This performs a dummy hash so these cases follow the same verification path
without revealing whether an account exists. `availability/3` also performs
the dummy hash before returning `:available`; invalid names and taken names
do not.

Each Auth operation emits an empty-measurement telemetry event with metadata
`%{peer: peer, outcome: outcome}`:

```elixir
[:alchemy_accounts, :auth, :register]
[:alchemy_accounts, :auth, :authenticate]
[:alchemy_accounts, :auth, :availability]
```

These events carry the peer address for a future request throttle. The peer
does not affect authentication decisions, and event metadata contains no
password or password hash.
