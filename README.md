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

## Plugin migrations

Plugins share `Alchemy.Repo` with core and define no repositories of their
own. Migrations do not run at boot.

`Alchemy.Plugin.Manifest` accepts a `migrations` field, which defaults to
`nil`. `nil` uses the plugin application's `priv/repo/migrations`. When
that directory is absent, the plugin contributes no migrations. A relative
path is resolved against the application directory. An absolute path is used
as written. An explicit path must be an existing directory.

`mix alchemy.migrate` runs core's migrations in
`apps/alchemy_core/priv/repo/migrations` first, then each configured plugin
in dependency order. Plugins left out of `config :alchemy_runtime, :plugins`
are not migrated. `mix alchemy.rollback --step N` reverts the N highest
applied versions across those sources; the default step is 1. If one of
those versions is no longer in a configured source, rollback stops and
reports the missing migration file. `mix alchemy.migrations` prints one line
per version: status, version, owner, and name. All three tasks accept
`--repo` (default `Alchemy.Repo`) and `--quiet`.

A version declared by two configured sources is an error. The migrator stops
before either migration runs and names both owners, for example
`migration version 20261204000100 is declared by both plugin_a and plugin_b`.

The Mix tasks run in the `alchemy_core` project, so a real umbrella plugin's
code must be on the code path. It is when the tasks are run from the
umbrella root.

In a release, use `Alchemy.Release` instead of Mix. `migrate/0` applies
pending migrations, `rollback/1` reverts that many highest versions (default
1), and `migrations/0` returns status:

```bash
bin/alchemy eval "Alchemy.Release.migrate()"
bin/alchemy eval "Alchemy.Release.rollback(1)"
bin/alchemy eval "Alchemy.Release.migrations()"
```

Plugin tests call `Alchemy.TestSupport.setup_database!/1` from
`test_helper.exs` with the plugin's OTP application atom. The helper migrates
core and those apps, then leaves the SQL sandbox in manual mode. It refuses
to run unless the repo pool is `Ecto.Adapters.SQL.Sandbox` and the database
host is local. Each test checks out a connection:

```elixir
# test_helper.exs
Alchemy.TestSupport.setup_database!([:my_plugin])
```

```elixir
setup do
  :ok = Ecto.Adapters.SQL.Sandbox.checkout(Alchemy.Repo)
end
```

`apps/alchemy_fixture_plugin` is a worked example.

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
`Alchemy.Repo` is defined by `alchemy_core`. See Plugin migrations for how
core and plugins apply migrations.

## Release

```bash
set -a; . ./.env.worktree; set +a
MIX_ENV=prod mix release
_build/prod/rel/alchemy/bin/alchemy start
```

The release needs `DB_PORT` in its environment and connects to `alchemy_dev`
unless `POSTGRES_DB` is set. It also accepts `DB_HOST`, `POSTGRES_USER`, and
`POSTGRES_PASSWORD` as described above.
