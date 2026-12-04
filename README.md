# Alchemy

Elixir umbrella for the Alchemy engine.

- `apps/alchemy_core` starts the shared infrastructure: config, registries,
  the shared `Alchemy.Repo`, and placeholders for the notifier, event bus, tick
  scheduler, entity, plugin, and connection supervisors and the TCP listener.
- `apps/alchemy_runtime` composes the release and reads an explicit plugin list
  (`config :alchemy_runtime, :plugins, []`). It owns no game rules.

## Running the suite

From the umbrella root:

```bash
bin/setup
set -a; . ./.env.worktree; set +a
mix deps.get && mix test
```

`bin/setup` starts a local Postgres on `127.0.0.1:$DB_PORT` and creates
`alchemy_dev` and `alchemy_test`. It is safe to run again.

### `DB_PORT`

`DB_PORT` is required and has no default. Each worktree gets its own port in
`.env.worktree`; `mix test` does not read that file, so export it in the shell
first, as above. With `DB_PORT` unset, startup fails with
`DB_PORT is required and has no default`. Only local database hosts
(`localhost`, `127.0.0.1`, or an absolute socket path) are accepted.

## Release

```bash
MIX_ENV=prod mix release
_build/prod/rel/alchemy/bin/alchemy start
```

The release needs `DB_PORT` (and optionally `POSTGRES_USER` /
`POSTGRES_PASSWORD`) in its environment and connects to `alchemy_dev`.
