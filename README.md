# Alchemy

Elixir umbrella for the Alchemy engine.

- `apps/alchemy_core` starts shared infrastructure, including the plugin loader
  and read-only plugin registry. The TCP listener remains a placeholder.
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

Several entries remain placeholders; their planned implementation is tracked
in issues #3 (connections), #4 (notifier), #30 (event bus), #31 (tick
scheduler), and #32 (entities). The listener currently opens no socket.

## Plugins

Configure plugins as an explicit list of OTP application atoms. Each
application must be available on the release code path and set
`config :plugin_app, :plugin_manifest, MyPlugin.Manifest`. Core loads only
applications in this list; it does not scan modules or loaded applications.
Changing the list requires a release change; hot loading is not supported.

The manifest module implements `Alchemy.Plugin` and returns an
`Alchemy.Plugin.Manifest`. Its `contract_version` must equal
`Alchemy.Plugin.contract_version/0`. For example:

```elixir
defmodule MyPlugin.Manifest do
  @behaviour Alchemy.Plugin

  @impl true
  def manifest do
    %Alchemy.Plugin.Manifest{
      id: :my_plugin,
      version: "1.0.0",
      contract_version: Alchemy.Plugin.contract_version(),
      registrations: [
        %Alchemy.Plugin.Registration{
          type: :commands,
          key: :hello,
          owner: :my_plugin,
          module: MyPlugin.Hello,
          contract_version: Alchemy.Plugin.contract_version(),
          metadata: %{}
        }
      ]
    }
  end
end
```

Add the OTP app to runtime config to load it:

```elixir
config :alchemy_runtime, :plugins, [:my_plugin]
```

`Alchemy.Plugin.Registration` supports `:protocol_handlers`, `:entity_types`,
`:commands`, `:rulesets`, `:event_handlers`, and `:scheduled_systems`. Look up
an entry with `AlchemyCore.PluginRegistry.fetch(type, key)`; it returns
`{:ok, registration}` or `:error`. Startup validates dependencies and
contracts before the listener stage. Missing dependencies, dependency cycles,
duplicate plugin IDs or `{type, key}` entries, and contract mismatches stop
startup. Plugin child workers run under a per-plugin supervisor; exhausting
that supervisor's restart limit stops the plugin subtree without stopping core.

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
