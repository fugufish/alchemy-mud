# Alchemy

Elixir umbrella for the Alchemy engine.

- `apps/alchemy_core` starts shared infrastructure, including the plugin loader,
  read-only plugin registry, and configurable Telnet TCP listener.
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
in issues #4 (notifier), #30 (event bus), #31 (tick scheduler), and #32
(entities).

## Telnet socket server

Core starts a TCP listener after plugin registration succeeds. If plugin
validation fails, startup stops before the listener starts, so no listening
port opens. The default transport is `AlchemyCore.Transport.ThousandIsland`;
the connection pipeline talks to the `AlchemyCore.Transport` behaviour through
a handle, so another adapter can be selected with the listener's `:transport`
option. An adapter implements `child_spec/1`, `listener_port/1`, `send/2`,
`ack/1`, and `close/1`.

`MUD_PORT` is required, has no default, and must be an integer from 1 through
65535. Set it in the environment before starting the application. The test
runtime still requires `MUD_PORT`, but binds its application listener to port
`0` so the operating system chooses an available port. Tests can read the
actual port with `AlchemyCore.TcpListener.port/0`.

The listener configuration in `config/config.exs` sets the transport and
connection defaults. Register protocol handlers in a plugin manifest using
`:protocol_handlers`, then enable their registration keys in
`connection: [protocol_handlers: [...]]`:

```elixir
defmodule MyPlugin.Telnet do
  @behaviour Alchemy.Protocol.Handler

  @impl true
  def options, do: [42]

  @impl true
  def init(_opts), do: {:ok, %{active: false}, [{:will, 42}]}

  @impl true
  def negotiate({:do, 42}, state), do: {:ok, %{state | active: true}, []}
  def negotiate(_event, state), do: {:ok, state, []}

  @impl true
  def decode(_event, state), do: {:pass, state}

  @impl true
  def encode(_message, _state), do: :pass

  @impl true
  def output_transform(%{active: true}), do: {MyPlugin.Transform, nil}
  def output_transform(_state), do: nil
end

defmodule MyPlugin.Transform do
  @behaviour Alchemy.Protocol.Transform

  @impl true
  def transform(bytes, state), do: {bytes, state}
end
```

For example, a plugin manifest can register the handler as
`%Alchemy.Plugin.Registration{type: :protocol_handlers, key: :telnet,
owner: :my_plugin, module: MyPlugin.Telnet, contract_version:
Alchemy.Plugin.contract_version(), metadata: %{}}`. Enable it with:

```elixir
config :alchemy_core, AlchemyCore.TcpListener,
  connection: [protocol_handlers: [:telnet]]
```

Each handler owns the option codes returned by `options/0`; codes must be
unique among active handlers. `init/1` and `negotiate/2` return negotiation
output. An offer arms an independent `negotiation_timeout_ms` timer (5 seconds
by default). If unanswered, the option is refused and the handler receives
`negotiate({:timeout, option}, state)`; the connection stays open. After each
`negotiate/2` call, that call's negotiation output is queued first, then the
optional `output_transform/1` is checked. The transform applies only to later
output, so the reply that enables it remains untransformed.

Handlers can turn Telnet lines, subnegotiations, and commands into frames with
`decode/2`, and encode application messages with `encode/2`. The first handler
to claim an event or message wins. Unclaimed lines become `{:line, binary}`
frames; unclaimed `{:text, iodata}` messages receive base NVT encoding
(`0xFF` is doubled and line feeds become CRLF). Other unclaimed messages are
dropped.

`Alchemy.Session` receives decoded frames and returns output messages. Its
`init/2` context includes the connection pid, peer address, and negotiated
option states; `handle_frame/2` processes each frame, and optional
`terminate/2` runs when the connection stops. A session may stop after returning
final output, which is drained before the socket closes. The default
`AlchemyCore.Session.Noop` discards frames. Login and character selection are
planned for issue #17 and are not implemented here.

Connection limits are configured under the listener's `:connection` key:

| Option | Default | Behavior |
| --- | ---: | --- |
| `:max_frame_bytes` | `4_096` | Maximum bytes retained for a line or Telnet subnegotiation. |
| `:oversize_policy` | `:truncate` | `:truncate` keeps the first limit bytes and discards through the terminator; `:disconnect` closes as soon as the frame exceeds the limit. |
| `:max_output_queue_bytes` | `262_144` | Maximum queued outbound bytes, including the write in flight. Exceeding it closes the slow client. |
| `:idle_timeout_ms` | `1_800_000` (30 min) | Inbound data resets this timer; output does not. |
| `:negotiation_timeout_ms` | `5_000` (5 s) | Maximum wait for each outstanding option offer; independent of idle timeout. |

The default TCP transport uses `send_timeout: 5_000` ms. A session's final
output drains before a graceful close; if a client stops reading, the socket is
closed when the bounded send times out. Queue overflow emits the telemetry
event `[:alchemy, :connection, :slow_client_disconnect]` once per connection,
with measurements `%{queued_bytes: n, limit_bytes: limit}` and metadata
`%{connection: pid, connection_id: ref, peer: peer, transport: adapter}`.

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
