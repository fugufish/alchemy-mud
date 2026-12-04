# Alchemy

Elixir umbrella for the Alchemy engine.

- `apps/alchemy_core` starts the shared infrastructure: config, registries,
  the shared `Alchemy.Repo`, and placeholders for the notifier, event bus, tick
  scheduler, entity, plugin, and connection supervisors and the TCP listener.
- `apps/alchemy_runtime` composes the release and reads an explicit plugin list
  (`config :alchemy_runtime, :plugins, []`). It owns no game rules.

## Umbrella and startup

The root Mix project builds the `alchemy` release from the two apps above.
Core starts one `:one_for_one` supervisor in this order:

1. `AlchemyCore.Config`
2. `AlchemyCore.Registries`
3. `Alchemy.Repo`
4. `AlchemyCore.Notifier`
5. `AlchemyCore.EventBus`
6. `AlchemyCore.TickScheduler`
7. `AlchemyCore.EntitySupervisor`
8. `AlchemyCore.PluginSupervisor`
9. `AlchemyCore.ConnectionSupervisor`
10. `AlchemyCore.TcpListener`

Several entries are placeholders. Their planned implementation is tracked in
issues #2 (plugin loading), #3 (connections), #4 (notifier), #30 (event bus),
#31 (tick scheduler), and #32 (entities). The listener currently opens no
socket. With the configured empty plugin list, the runtime and plugin
supervisors have no children.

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

`DB_HOST` defaults to `127.0.0.1`; `bin/setup` only provisions TCP Postgres on
that host, so it rejects a socket path. `POSTGRES_USER` and
`POSTGRES_PASSWORD` default to the local throwaway values `postgres`;
`POSTGRES_DB`, if set, selects the database. Otherwise tests use
`alchemy_test` and other environments use `alchemy_dev`. The shared
`Alchemy.Repo` is defined by `alchemy_core`. Core migration files belong in
`apps/alchemy_core/priv/repo/migrations`. This skeleton does not run migrations;
plugin migration paths and a release migration task are planned in issue #33.

## Release

```bash
set -a; . ./.env.worktree; set +a
MIX_ENV=prod mix release
_build/prod/rel/alchemy/bin/alchemy start
```

The release needs `DB_PORT` in its environment and connects to `alchemy_dev`
unless `POSTGRES_DB` is set. It also accepts `DB_HOST`, `POSTGRES_USER`, and
`POSTGRES_PASSWORD` as described above.
