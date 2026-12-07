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

Several entries remain placeholders: Notifier (#4) and TickScheduler (#31).

## Entities

`AlchemyCore.EntitySupervisor` attaches one in-memory entity subtree per ID.
Implement `Alchemy.Entity` (`init/1`, `handle_event/2`, and `terminate/2`),
then call `attach/4`; it validates the callbacks and returns only when the
entity is ready. Those required callbacks run in the entity server. Optional
`child_specs/1` runs in the Branch process during attach and restart to define
the entity's supporting processes; it should not rely on `self()` or
process-local state. Use `detach/1`, `status/1`, and `whereis/1` to manage and
inspect attachments. The entity's first initialization and child starts
should be fast because they block other operations on the shared entity root.

Dispatch to an entity with an event whose target is `{:entity, id}` and whose
topic is unset. `dispatch/1,2` waits for `handle_event/2` and returns its reply
in the results; `emit/1` is best effort and drops events when the entity is
absent or restarting. A subtree failure restarts that entity alone within its
configured restart limit; initial attach failures are returned to the caller.
Failures after attachment emit `[:alchemy, :entity, :failed]` telemetry. The
full lifecycle, dispatch errors, and telemetry metadata are documented in
[`Alchemy.Entity`](apps/alchemy_core/lib/alchemy/entity.ex),
[`AlchemyCore.EntitySupervisor`](apps/alchemy_core/lib/alchemy_core/entity_supervisor.ex),
and [`AlchemyCore.EventBus`](apps/alchemy_core/lib/alchemy_core/event_bus.ex).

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

## Event bus

`AlchemyCore.EventBus` routes an in-memory `Alchemy.Event` envelope to sync
handlers and async subscribers. It is not an event store: events are not
persisted or replayed, and in-flight or queued events are lost on a restart.
Plugin subscriptions are restored from the plugin registry after a bus
restart (issue #22). Durable delivery belongs to the notifier (issue #4).

### Envelopes

| Field | Set by | Notes |
| --- | --- | --- |
| `id` | bus | Non-empty binary; `Alchemy.Event.new/1` generates it. |
| `type` | caller | Atom other than `nil`, `true`, or `false`. |
| `schema_version` | caller | Must be `1`; the only supported version. |
| `source` | caller | Any non-nil term. |
| `target` | caller | Any term; mutually exclusive with `topic`. |
| `topic` | caller | Atom; mutually exclusive with `target`. |
| `correlation_id` | caller or bus | Root default is the event `id`; `emit/1` sets it from the cause. |
| `causation_id` | caller or bus | Root default is `nil`; `emit/1` sets it to the cause `id`. |
| `seq` | route worker | Starts at 1 per worker lifetime. |
| `timestamp` | bus | UTC `DateTime`; `Alchemy.Event.new/1` generates it. |
| `payload` | caller | Map, default `%{}`. |

`id`, `seq`, and `timestamp` are bus-assigned. Passing any of them to
`Alchemy.Event.new/1`, `dispatch/2`, or `emit/1` is rejected with reason
`{:bus_assigned, field}`.

`new/1` accepts a map or keyword list and returns `{:ok, event}` or
`{:error, %Alchemy.Event.ValidationError{field: field, reason: reason}}`.
The exception message names the field. Reasons include:

- `{:missing, field}`, including `field: :target_or_topic` when neither route
  field is set;
- `{:conflict, [:target, :topic]}` when both are set;
- `{:unsupported, version}` for any `schema_version` except `1`;
- `{:invalid, value}` for a wrong-typed field;
- `{:unknown_field, key}` for an attribute the envelope does not define;
- `{:bus_assigned, field}` for a caller-supplied bus field.

```elixir
{:ok, event} =
  Alchemy.Event.new(%{
    type: :player_said,
    schema_version: 1,
    source: {:plugin, :my_plugin},
    target: {:player, 42},
    payload: %{text: "hello"}
  })
```

A root event's `correlation_id` defaults to its own `id` when omitted or
`nil`; `causation_id` defaults to `nil`. Inside a handler, `emit/1` copies the
handled event's `correlation_id` and sets `causation_id` to its `id`.
Supplying either key inside a handler returns
`{:error, %Alchemy.Event.ValidationError{reason: {:set_by_bus, field}}}` and
fires `event.rejected` telemetry. A handler that spawns processes must pass
the ids from `current_event/0` explicitly.

### Dispatch and emit

`dispatch/2` validates the attributes, routes the event, and waits for its
sync handlers. It returns:

- `{:ok, event, results}`, where `results` is `[{subscription_id, value}]` in
  run order; a handler returning `:ok` contributes `:ok`;
- `{:error, %Alchemy.Event.ValidationError{}}` before any handler runs;
- `{:error, %AlchemyCore.EventBus.HandlerError{}}` for the first failing sync
  handler;
- `{:error, :timeout}` when the timeout expires; the event may still be
  handled;
- `{:error, {:route_down, reason}}` when the route worker cannot be started or
  exits during the dispatch call, for example while the bus is restarting;
- `{:error, :nested_dispatch}` when called from inside a handler.

The default timeout is 5 seconds. Override it with `dispatch(attrs,
timeout: 2_000)`; `timeout: nil` also uses the 5 second default.

`emit/1` validates and casts the event to its route without waiting. It
returns `{:ok, event}` or `{:error, %Alchemy.Event.ValidationError{}}`, and
`{:error, {:route_down, reason}}` when the route cannot start. A cast lost
because the worker dies before handling it is not reported. Sync handler
failures of an emitted event only fire telemetry and a log entry.

Handlers must use `emit/1` for further events: `dispatch/2` inside a handler
returns `{:error, :nested_dispatch}`. `emit/1` also fills the correlation and
causation ids:

```elixir
AlchemyCore.EventBus.dispatch(%{
  type: :player_said,
  schema_version: 1,
  source: {:plugin, :my_plugin},
  target: {:player, 42},
  payload: %{text: "hello"}
})
#=> {:ok, %Alchemy.Event{}, [{{:plugin, :my_plugin, {:my_plugin, :on_say}}, :ok}]}
```

```elixir
def handle_event(event, _config) do
  AlchemyCore.EventBus.emit(%{
    type: :player_heard,
    schema_version: 1,
    source: {:plugin, :my_plugin},
    target: {:player, 42},
    payload: event.payload
  })
end
```

### Routing and ordering

An event's route is `{:target, target}` or `{:topic, topic}`. Each route has
one worker that handles one event at a time, so each submitter's events for
that route are handled in submission order. There is no ordering across
routes. `seq` counts events within one route worker's lifetime only: it
starts at 1 and restarts at 1 when the worker is replaced.

Route workers are `:temporary`; a crashed worker stops, and the next
submission starts a new one. `stop_route/1` stops a worker and drops the
events still queued to it.

Matching sync handlers run in ascending `{order, id}` order. `order` is an
integer defaulting to `0`, and `id` sorts in Erlang term order. The first
failure stops the chain, is returned to the `dispatch/2` caller as an
`AlchemyCore.EventBus.HandlerError`, fires `handler.failed` telemetry, and
skips async delivery. A handler failure never crashes the route worker.
`HandlerError.kind` is `:error` for `{:error, reason}` or an unexpected
return, and `:raise`, `:throw`, or `:exit` for those failures.

### Async delivery

Async subscribers receive the event only after the whole sync chain succeeds.
Delivery is in-memory and best effort. Each subscriber holds at most its
`queue_limit` events (default `1_000`); the newest event beyond that is
dropped with `subscriber.dropped` telemetry and reason `:full`. An event for
a subscriber whose worker is not registered is dropped with reason
`:unavailable`. Events queued in a crashed or replaced subscriber are lost,
and reinstalling plugin handlers drops events still queued in the old
workers.

An async handler failure fires `subscriber.failed` telemetry and an error log,
and the worker continues with its next event.

### Subscriber crashes

Every async subscription runs in its own worker, started fresh on each
restart with a new reference and counter. A `:normal` or `:shutdown` exit is
ignored, as is a `{:shutdown, reason}` exit. Any other exit restarts the
worker; more than three such crashes in a rolling 5 second window disables
the subscription. A disabled subscription is removed from routing and fires
`subscriber.disabled` telemetry.

A failed plugin subscription stays disabled until the next
`install_plugin_handlers/1` call or a bus restart. A failed runtime
subscription stays disabled until it is unsubscribed and subscribed again.

`AlchemyCore.EventBus` is a `:rest_for_one` supervisor of the subscriber
supervisor, `AlchemyCore.EventBus.Subscriptions`, and the route supervisor. If
`Subscriptions` restarts, route workers stop and start again on their next
submission, runtime subscriptions are lost, and plugin subscriptions are
restored from the plugin registry. Worker crashes do not consume a
supervisor's restart intensity.

### Plugin handlers

An `:event_handlers` registration becomes a subscription with id
`{:plugin, owner, key}`. Runtime subscription ids may not use that shape.
`module` must implement `Alchemy.EventHandler`; `handle_event/2` receives the
event and the registration's `config`. Return `:ok` or `{:ok, value}` for
success. The value from a sync handler appears in the dispatch results.
`{:error, reason}`, a raise, a throw, or an exit counts as a failure.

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
          type: :event_handlers,
          key: {:my_plugin, :on_say},
          owner: :my_plugin,
          module: MyPlugin.OnSay,
          contract_version: Alchemy.Plugin.contract_version(),
          metadata: %{
            filter: %{type: :player_said},
            mode: :sync,
            order: 10,
            config: %{reply: true}
          }
        },
        %Alchemy.Plugin.Registration{
          type: :event_handlers,
          key: {:my_plugin, :audit_say},
          owner: :my_plugin,
          module: MyPlugin.AuditSay,
          contract_version: Alchemy.Plugin.contract_version(),
          metadata: %{
            filter: %{type: :player_said},
            mode: :async,
            queue_limit: 500
          }
        }
      ]
    }
  end
end

defmodule MyPlugin.OnSay do
  @behaviour Alchemy.EventHandler

  @impl true
  def handle_event(event, _config), do: {:ok, %{handled: event.id}}
end

defmodule MyPlugin.AuditSay do
  @behaviour Alchemy.EventHandler

  @impl true
  def handle_event(event, _config), do: {:ok, %{audited: event.id}}
end
```

The metadata keys are:

- `:filter` (required) - `:all`, or a non-empty map with any of `:type`,
  `:topic`, and `:target`. A present key matches by exact equality.
- `:mode` (required) - `:sync` or `:async`.
- `:order` - integer, default `0`. Orders sync handlers.
- `:exclusive` - any non-nil term naming a slot only one subscription may
  fill.
- `:queue_limit` - positive integer, default `1_000`. Used by async handlers.
- `:config` - passed as the second argument of `handle_event/2`; default `nil`.

Other metadata keys are ignored. Only an omitted optional key takes its
default; a present `nil` for `:order`, `:queue_limit`, or `:exclusive` is
invalid. An invalid event handler fails startup with
`{:invalid_event_handler, detail}`.

Because `key` is the registry identity, two plugins that both register
`:event_handlers` key `:on_say` fail startup with a duplicate `{type, key}`
error, as any other registry type would. Prefer plugin-namespaced keys such
as `{:my_plugin, :on_say}`. Handlers with the same filter do not collide; each
one runs. The `exclusive` metadata is the only cross-plugin slot rule: two
`:event_handlers` registrations that share a non-nil `exclusive` term fail
startup with `{:duplicate_exclusive_key, :event_handlers}`.
At runtime, `subscribe/1` with an `exclusive` key already used by another
subscription returns `{:error, {:exclusive_conflict, key}}`.

At startup `AlchemyCore.PluginSupervisor` passes every `:event_handlers`
registration to `AlchemyCore.EventBus.install_plugin_handlers/1`, which
replaces all plugin subscriptions; an error aborts startup before the
listener starts. `subscribe/1` and `unsubscribe/1` manage runtime
subscriptions. Plugin subscriptions cannot be unsubscribed
(`{:error, :plugin_owned}`).

### Telemetry

The bus emits these events:

| Event | Measurements | Metadata |
| --- | --- | --- |
| `[:alchemy, :event_bus, :event, :rejected]` | `%{count: 1}` | `field`, `reason`, `error` |
| `[:alchemy, :event_bus, :handler, :failed]` | `%{count: 1}` | `subscription_id`, `owner`, `event_id`, `type`, `kind`, `reason` |
| `[:alchemy, :event_bus, :subscriber, :failed]` | `%{count: 1}` | `subscription_id`, `owner`, `event_id`, `type`, `kind`, `reason` |
| `[:alchemy, :event_bus, :subscriber, :dropped]` | `%{count: 1, queue_len: n}` | `subscription_id`, `owner`, `event_id`, `type`, `limit`, `reason` |
| `[:alchemy, :event_bus, :subscriber, :disabled]` | `%{count: 1}` | `subscription_id`, `owner`, `crashes`, `reason` |

`subscriber.dropped` metadata `reason` is `:full` or `:unavailable`.
`subscriber.disabled` metadata `crashes` is the crash count in the current
window.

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
`alchemy_dev` and `alchemy_test`. It is safe to run again. Export both `DB_PORT`
and `MUD_PORT` before `mix test`; the test listener binds to port `0`, but the
configuration still requires `MUD_PORT`.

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

## Notifier queue

`AlchemyCore.Notifier.enqueue(attrs, repo: repo)` commits a typed inbound
command or outbound presentation message and returns
`{:ok, %{id: id, route_key: route, sequence: sequence}}`, or `{:error, reason}`.
The `repo:` option defaults to `Alchemy.Repo`. An inbound message supplies a
nonempty `route_key`; an outbound message supplies a `session_id` and
`session_incarnation`, from which the queue derives its route. Both supply an
allowlisted `message_type`, JSON-compatible payload, and `schema_version: 1`.
Apply the core database migrations before enqueueing; the application does not
migrate at startup. For example, an inbound command can be queued with:

```elixir
AlchemyCore.Notifier.enqueue(%{
  direction: :inbound,
  route_key: "player:42",
  message_type: :command,
  payload: %{name: "look"},
  schema_version: 1
})
```

Inbound route keys cannot use the reserved `session:` prefix. The currently
supported pairs are inbound `:command` and outbound `:presentation`. Payloads
must be JSON-compatible maps.
The default receiver dispatches inbound commands to `EventBus` and hands
outbound presentation to `Connection.push/2`. A custom receiver uses
`deliver(%AlchemyCore.Notifier.Delivery{}, arg)` and returns `:ok` only after
acceptance, or `{:error, reason}`. The delivery struct contains the stable
`id`, `direction`, `route_key`, `sequence`, `message_type`, `payload`,
`schema_version`, `session_id`, and `incarnation`.

Delivery is at least once: a lease can expire after acceptance but before its
ack is stored. Consumers needing one logical effect must deduplicate by the
stable message ID; inbound EventBus payloads include it as `queue_message_id`.
Only the earliest nonterminal message on each route can be claimed. Other
routes progress independently. A failed delivery retries with bounded
exponential delay (up to 30 seconds) and reaches `dead_letter` after three
chargeable attempts by default; terminal rows release the route. A closed
outbound session postpones delivery without charging an attempt until its
enqueue-time TTL expires (five minutes by default). A worker TTL can shorten
that stamped TTL, but cannot extend it. An inbound route or bus restart also
postpones without charging while the row is younger than five minutes; after
that cap, failures consume attempts and can dead-letter. A replacement session
incarnation has a separate route and never receives the old incarnation's
queued message. `SessionRoutes` holds local monitored bindings, so v1 outbound
workers must run on the node with those bindings.

The Postgres table is authoritative. `LISTEN/NOTIFY` wakes workers promptly;
regular polling recovers missed notifications, expired leases, and messages
after listener reconnect. If Postgres is unavailable, enqueue returns a
tagged database error and workers remain alive and keep polling. Message
transition telemetry uses `[:alchemy, :notifier, :message, event]`, where
`event` is `:claimed`, `:acked`, `:failed`, `:dead_lettered`, or `:expired`;
each carries `%{count: 1}` and message ID, route, and sequence metadata.
Calling `AlchemyCore.Notifier.metrics(repo: repo)` returns a snapshot and emits
`[:alchemy, :notifier, :metrics]` on success. `queue_depth` counts pending
(including delayed) and leased rows; `oldest_message_age_ms` measures the
oldest of those rows using Postgres time, or zero when empty. `attempt_count`
and `failure_count` sum persisted values over all retained rows;
`dead_letter_count` counts rows currently in `dead_letter`. A failed scrape
returns `{:error, :database_unavailable}` without a snapshot event. Retention
of acknowledged rows is outside this queue's current scope.
