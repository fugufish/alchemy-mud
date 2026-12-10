# Alchemy

Elixir umbrella for the Alchemy engine.

- `apps/alchemy_core` starts shared infrastructure, including the plugin loader,
  read-only plugin registry, and configurable Telnet TCP listener.
- `apps/alchemy_runtime` composes the release and reads an explicit plugin list
  (`config :alchemy_runtime, :plugins, [:alchemy_telnet]`). A release can
  replace it at boot with `ALCHEMY_PLUGINS`. See
  [Baseline Telnet options](#baseline-telnet-options) to opt out and
  [`ALCHEMY_PLUGINS`](#alchemy_plugins) to compose the list. It owns no game
  rules.
- `apps/alchemy_world` is an optional plugin for durable world → area → zone →
  room containers. It is included in the release but not enabled by default;
  set `ALCHEMY_PLUGINS=alchemy_world,alchemy_telnet` at startup to enable it
  while keeping Telnet. See the [Alchemy World README](apps/alchemy_world/README.md)
  for its spawn API and hierarchy rules.

## Umbrella and startup

The root Mix project builds the `alchemy` release from the two apps above.
Core starts one `:one_for_one` supervisor in this order:

1. `AlchemyCore.Config`
2. `AlchemyCore.Registries`
3. `Alchemy.Repo`
4. `AlchemyCore.Notifier`
5. `AlchemyCore.EventBus`
6. `AlchemyCore.TickScheduler`
7. `AlchemyCore.TickScheduler.DispatchSupervisor`
8. `AlchemyCore.EntitySupervisor`
9. `AlchemyCore.PluginSupervisor`
10. `AlchemyCore.ConnectionSupervisor`
11. `AlchemyCore.TcpListener`

## Entities

`AlchemyCore.EntitySupervisor` attaches one in-memory entity subtree per ID.
Implement `Alchemy.Entity` (`init/1`, `handle_event/2`, and `terminate/2`),
then call `attach/4`; it validates the callbacks and returns only when the
entity is ready. Those required callbacks run in the entity server. Optional
`child_specs/1` runs in the Branch process during attach to define the entity's
supporting processes; it should not rely on `self()` or process-local state.
For non-container entities (root or parented), it runs again on each subtree
restart. Containers reuse their initial specs for internal restarts. Use
`detach/1`, `status/1`, and
`whereis/1` to manage and inspect attachments. A root entity's first
initialization and child starts block other operations on the shared entity
root; a parented child's first start blocks operations on its container's
Contents.

An entity can opt into container behavior with the optional `container?/0`
callback or `container: true` at attach time. Attach a child with
`parent: container_id`; it gets its own entity address and Branch under the
container's `Contents` supervisor. `EntitySupervisor.children/1` (or
`Entity.Server.children/1` from a ready server) lists its live child IDs.
Containers use `:rest_for_one`: a failed helper restarts it and later
processes, a Contents failure restarts Contents and the server, and a server
failure restarts only the server. Child give-up sends a `:child_failed` event
to the container; parented-child restarts and give-ups also emit
`[:alchemy, :entity, :child, :restarted]` and
`[:alchemy, :entity, :child, :gave_up]` telemetry events. See
[`AlchemyCore.EntitySupervisor`](apps/alchemy_core/lib/alchemy_core/entity_supervisor.ex)
for parent attach errors and listing results, and
[`AlchemyCore.Entity.Branch`](apps/alchemy_core/lib/alchemy_core/entity/branch.ex)
for restart behavior and telemetry metadata.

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

### Durable entities

Registered entity types can be spawned with `Alchemy.Entity.Spawn.spawn/4`.
Durable servers save dirty components every 5 seconds by default. Override the
interval with `config :alchemy_core, AlchemyCore.Entity.Server,
flush_interval_ms: 10_000`. `AlchemyCore.Entity.Server.flush(pid)` saves now and
returns `{:ok, snapshot}` or `{:error, reason}`; `pause_flush(pid)` cancels the
timer for that server incarnation. Use `dispatch_and_save(pid, event)` when an
event must commit before its caller continues; it returns `{:ok, reply}` or an
error. `AlchemyCore.Entity.Loader` prepares at most 8 child snapshots at once
per container by default. Set `config :alchemy_core, AlchemyCore.Entity.Loader,
load_cap: 4` to change that bound.

Set `config :alchemy_core, AlchemyCore.Entity.BootLoader, world_id: id` to load
a saved world after plugin registration. The default is `nil`, which skips
world loading. `AlchemyCore.TcpListener` can accept connections before the
world has attached. A failed first world attach also emits the offline event;
the application keeps running. If a world goes offline, it emits
`[:alchemy, :entity, :world, :offline]` with `%{count: 1}` and metadata
`%{entity_id: id, severity: :critical, reason: reason}`. An
`EntitySupervisor` restart does not reattach the world automatically.

Durability is bounded by the last successful flush: a hard crash loses changes
made since then. Callback crashes and `:kill` do not flush those changes;
only a `:normal`, `:shutdown`, or `{:shutdown, _}` exit attempts a final flush,
and normal termination is best effort. When a durable child Branch gives up,
its container quarantines the child so later load passes skip it. A world root
that gives up emits the world-offline event without being quarantined, so the
next application start tries to attach it again. Transient entities, unknown
entity types, and Store load failures are not quarantined. An administrator can call
`AlchemyCore.Entity.Quarantine.clear(id)`; the row is unmarked immediately,
but the entity returns only on the next load pass.

Loader telemetry uses `%{count: 1}` measurements. `[:alchemy, :entity,
:unknown_type]` metadata is `%{entity_id: id, parent_id: parent,
owner_plugin: owner, type: type}`; `[:alchemy, :entity, :load_failed]` uses
`%{entity_id: id, parent_id: parent, reason: reason}`. The loader prepare span
uses `[:alchemy, :entity, :loader, :prepare, :start]` and
`[:alchemy, :entity, :loader, :prepare, :stop]` with
`%{entity_id: id, parent_id: parent}` and `%{count: 1}`. Quarantine set and
cleared events use `[:alchemy, :entity, :quarantine, :set]` and
`[:alchemy, :entity, :quarantine, :cleared]`; set metadata adds `reason`,
while cleared metadata contains `entity_id` and `parent_id`.

### Entity index and queries

`AlchemyCore.Entity.Index` is an in-memory index of which ready entities have
which component keys and which parent they have. It stores membership only,
never component values, and it covers this node only. An entity appears once
its server is ready and disappears when it detaches, crashes, or is killed.
Entities created with `Alchemy.Entity.Spawn.spawn/3` are indexed from their spawned
components automatically; later `Alchemy.Entity.Components` writes keep the
index current.

- `Index.with_component(key)` returns the ids that have `key`.
- `Index.with_components([key, ...])` returns the ids that have every key.
- `Index.children_of(parent_id)` returns the ready children of a container.

Results are ids only, in no guaranteed order. A query racing a crash that the
index has not processed yet may still return that id. Entities that are saved
but not loaded are not in the index; query Postgres for them explicitly with
`AlchemyCore.Entity.Store.Query.with_component/2`, `with_components/2`, or
`children_of/2`, which read the last saved rows.

**A system never changes component data directly.** It queries ids and emits
an event to each entity, which applies the change in its own `handle_event/2`.
`Alchemy.Systems` does this from inside any handler, including a
`:scheduled_systems` handler:

```elixir
def handle_event(%Alchemy.Event{type: :system_tick}, _config) do
  attrs = %{
    type: :regen,
    schema_version: 1,
    source: {:system, :regen},
    payload: %{amount: 1}
  }

  case Alchemy.Systems.emit_matching(:health, attrs) do
    {:ok, _sent} -> :ok
    {:error, reason, _sent} -> {:error, reason}
  end
end
```

A handler must return `:ok`, `{:ok, value}`, or `{:error, reason}`, so map
the helper's three-element error tuple rather than returning it directly.

`emit_matching/2` takes one key or a list, `emit_children/2` takes a container
id, and `emit_each/2` takes a list of ids. `attrs` is a map, a keyword list, or
a function from id to attrs, and must not set `:target`. Each returns
`{:ok, sent_ids}` or `{:error, reason, sent_ids}`. The helper only uses
`AlchemyCore.EventBus.emit/1`, because a handler cannot nest `dispatch`; see
[`Alchemy.Systems`](apps/alchemy_core/lib/alchemy/systems.ex).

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

`WEB_PORT` follows the same rules for the web plugin's HTTP listener: it is
required, has no default, and must be an integer from 1 through 65535. Under
`MIX_ENV=test` it is still required, while the HTTP listener binds to port
`0`. `WEB_BIND` sets the listener address and defaults to `127.0.0.1`.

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
Alchemy.Plugin.contract_version(), metadata: []}`. Enable it with:

```elixir
config :alchemy_core, AlchemyCore.TcpListener,
  connection: [protocol_handlers: [:telnet]]
```

This replaces the `protocol_handlers` list only. The default `handlers:` entry
stays, so `AlchemyTelnet.Handler` is still appended and claims options 0, 3,
and 6. The custom handler must not claim those options.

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
(`0xFF` is doubled, bare carriage returns become `CR NUL` per RFC 854, and
line feeds become `CRLF`). Other unclaimed messages are dropped.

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

### Baseline Telnet options

The `:alchemy_telnet` plugin registers `:telnet_baseline`, which handles
BINARY (0), SUPPRESS-GO-AHEAD (3), and TIMING-MARK (6). The plugin is enabled
by default in the `alchemy` release. `config/config.exs` lists the plugin, the
registration key, and a handler map that offers SGA and then BINARY:

```elixir
config :alchemy_runtime, :plugins, [:alchemy_telnet]

config :alchemy_core, AlchemyCore.TcpListener,
  connection: [
    protocol_handlers: [:telnet_baseline],
    handlers: [
      %{module: AlchemyTelnet.Handler, offer: [{:will, 3}, {:will, 0}]}
    ]
  ]
```

In a release, `ALCHEMY_PLUGINS` replaces this list at boot without a rebuild.
Include `alchemy_telnet` in the value to keep baseline Telnet; see
[`ALCHEMY_PLUGINS`](#alchemy_plugins).

Those two `WILL`s are the first bytes a client receives. A matching `DO`
settles without a second `WILL`.

The registration metadata is still `[]`, and the map is merged onto that
registration rather than registered as a second owner. A handler whose
`:offer` is empty makes no unsolicited offers. It answers `DO 0` with
`WILL 0`, and `WILL 0` with `DO 0`; it answers `DO 3` with `WILL 3`. Once
either side is enabled, duplicate positive requests get no additional reply.
The server refuses a client's `WILL 3` or `WILL 6` with `DONT 3` or
`DONT 6`: it does not ask the client to enable either option.

TIMING-MARK is a point-in-time request, so each `DO 6` gets `WILL 6` followed
immediately by `WONT 6`. Core's negotiation state ends at `:no`; the peer's
confirming `DONT 6` is ignored, and a later independent `DO 6` gets the same
two replies again. This avoids leaving option 6 enabled, which would cause core
to suppress subsequent requests.

To offer BINARY when the handler starts, use `offer: [{:will, 0}]` to request
the local side or `offer: [{:do, 0}]` to request the remote side. Either offer
can be crossed by the peer's matching request and settles without a duplicate
reply. `offer` accepts a list of `{:will | :do, 0 | 3}` entries; its default is
`[]`. Set `notify: pid` in the direct handler options to receive
`{:alchemy_telnet, :negotiated, event, state}` after each negotiation event for
options 0, 3, or 6. For `{:timeout, option}`, `state` reports the remote
(`:him`) Q-method state. Option 6 has no persistent Q-method state and reports
`nil`. Core times out unanswered offers after `negotiation_timeout_ms` (5
seconds by default); the handler clears timed-out Q-method state and leaves
the connection open.

To turn the plugin off, clear the plugin list and both handler fields together:

```elixir
config :alchemy_runtime, :plugins, []

config :alchemy_core, AlchemyCore.TcpListener,
  connection: [
    protocol_handlers: [],
    handlers: []
  ]
```

Clearing only `:plugins` leaves the listener unable to start. A release value
in `ALCHEMY_PLUGINS` that omits `alchemy_telnet` clears both listener fields for
you.

Sibling option plugins can use `AlchemyTelnet.QMethod` directly: keep the
result of `new/0` in handler state, use `request/4` for local offers and
`inbound/3` for peer verbs, and use `timeout/3` for core timeout events. The
helper tracks each `{side, option}` independently and implements RFC 1143's
`:no`, `:yes`, `:wantno`, and `:wantyes` states plus the `:empty`/`:opposite`
queue. When a handler emits `WONT` or `DONT` for a side that was `:yes` at the
start of its output batch, core also enters `:wantno` and forwards the peer's
real `DONT` or `WONT` to the owner. Pass that event to `inbound/3`; do not feed
a synthetic confirmation. A queued opposite enable is emitted then. Other code
can ask an option's owner to negotiate with
`AlchemyCore.Connection.request_option/3`, which delivers
`{:request, verb, option}` to the owner's `negotiate/2`.

### ECHO option

`apps/alchemy_echo` registers `:echo` (option 1) as an opt-in protocol plugin.
Add `:alchemy_echo` to `config :alchemy_runtime, :plugins` and `:echo` to
`connection: [protocol_handlers: [:telnet_baseline, :echo]]`.

For a password or login prompt, a session returns `AlchemyEcho.suppress()`
ahead of the prompt, as in `[AlchemyEcho.suppress(), {:prompt, "Password: "}]`,
to stop client local echo, then returns `[AlchemyEcho.restore(), ...]` once the
secret is read. Session callbacks run inside the connection, so they use these
message forms, which are queued in order with the messages around them. Code
outside the connection calls `AlchemyEcho.suppress/1` and
`AlchemyEcho.restore/1` with a connection pid; they return `:ok | {:error,
:invalid_request | :unowned_option | :slow_client | :closed | :in_connection}`
(`:ok` means the request was applied, not that the peer agreed;
`:in_connection` means the caller is the connection itself). ECHO state is per
connection and disappears on close; restore stays pending (`:wantno`) until the
client confirms, and no input is logged.

Outbound base NVT text encoding sends a bare carriage return as `CR NUL`,
keeps an existing `CR LF` pair unchanged, converts a bare line feed to
`CR LF`, and doubles each `0xFF` to `IAC IAC`. This behavior is in
`AlchemyCore.Telnet.Encoder.escape/1`; it applies to text output independently
of negotiation state.

### End of Record (EOR)

The `apps/alchemy_eor` app is the `:eor` plugin. It registers the `:eor`
protocol handler, which owns END-OF-RECORD (option 25). It is not enabled by
default. Add the plugin app to the runtime plugin list and its registration key
to the listener's protocol handlers:

```elixir
config :alchemy_runtime, :plugins, [:alchemy_eor, :alchemy_telnet]

config :alchemy_core, AlchemyCore.TcpListener,
  connection: [protocol_handlers: [:eor, :telnet_baseline]]
```

`:alchemy_eor` depends on `:alchemy_telnet`, and `:alchemy_telnet` must be on
the code path because the handler tracks option 25 with
`AlchemyTelnet.QMethod`. Core does not depend on `:alchemy_eor`. The listener
port still comes from `MUD_PORT`.

When a connection starts, the server offers `WILL 25`. A client's `DO 25`
accepts the offer, and a duplicate `DO 25` gets no reply. Once option 25 is
accepted, `DONT 25` disables it and gets one `WONT 25`. A `DONT 25` that
refuses the pending offer gets no reply. The server never asks the client to
enable EOR: it refuses an unsolicited `WILL 25` with `DONT 25`, and ignores
`WONT 25` while the client's side is already off. An unanswered offer times out
after `negotiation_timeout_ms` and leaves the option off.

Sessions mark prompts by returning `{:prompt, iodata}`. Without a claiming
handler, a prompt gets the same NVT encoding as `{:text, iodata}`. When the
server's side of option 25 is enabled, the EOR handler claims the prompt and
appends `IAC EOR` (`255, 239`) after that encoding. A prompt sent before the
client accepts, or after it disables the option, gets no marker. `{:text, _}`
output never gets one. The first handler to claim a message wins, so a handler
listed before `:eor` that claims `{:prompt, _}` prevents the marker.

`AlchemyEor.Handler.request_offer/1` returns `{:will, 25}` as negotiation
output after a refusal or disable; it returns no output while the option is on
or an offer is pending. A caller with the negotiation state can emit that
output with `AlchemyCore.Connection.Negotiation.emit/2`. The running connection
has no renegotiation entry point. An inbound `IAC EOR` from the client stays a
core `{:command, 239}` event and does not change the state of option 25.

### NAWS (option 31)

The `apps/alchemy_naws` app provides the `:naws` plugin, which registers the
`:naws` protocol handler for option 31 (NAWS) only. It is off by default. Add
the app to the runtime plugin list and its registration key to the listener's
protocol handlers; it can sit beside `:telnet_baseline`:

```elixir
config :alchemy_runtime, :plugins, [:alchemy_naws, :alchemy_telnet]

config :alchemy_core, AlchemyCore.TcpListener,
  connection: [protocol_handlers: [:naws, :telnet_baseline]]
```

At connection startup, the handler sends `IAC DO 31` to ask the client to
enable NAWS. It accepts `WILL 31`; a repeated `WILL 31` gets no additional
reply. `WONT 31` leaves the option off and produces no window frame. A client
`DO 31` is refused with `WONT 31`, since the server has no window to report.

After the client enables NAWS, it can send `IAC SB 31`, four dimension bytes,
and `IAC SE`. Width and height are unsigned 16-bit values in network byte
order. The core Telnet parser removes doubled `IAC` bytes from the body before
the plugin receives it; the handler does not unescape them again. Each valid
body becomes one session frame:

```elixir
{:naws, %{width: width, height: height}}
```

A zero dimension is reported as `:unknown`; nonzero dimensions remain in
`1..65535`. A short or long body, an aborted subnegotiation, or a body received
before `WILL 31` produces no frame and leaves the connection open.

For direct handler configuration, `notify: pid` sends
`{:alchemy_naws, :negotiated, event, {state, queue}}` after an owned
negotiation event. The plugin uses `AlchemyTelnet.QMethod` for negotiation and
does not change core Telnet parsing.

### GMCP

`apps/alchemy_gmcp` provides the `:gmcp` plugin and `:gmcp` protocol handler
registration for Telnet option 201. It is off by default. Enable it with:

```elixir
config :alchemy_runtime, :plugins, [:alchemy_gmcp, :alchemy_telnet]

config :alchemy_core, AlchemyCore.TcpListener,
  connection: [protocol_handlers: [:gmcp, :telnet_baseline]]
```

The handler uses `AlchemyTelnet.QMethod` for negotiation; keep
`:alchemy_telnet` in `:plugins` so `:telnet_baseline` stays registered. The
server offers `IAC WILL 201`, accepts the client's `IAC DO 201`, and refuses
`IAC WILL 201` with `IAC DONT 201`. It claims every `IAC SB 201`
subnegotiation, but delivers no session frame until the local side of option
201 is enabled (`:yes`). Invalid GMCP bodies are also claimed without producing
a frame.

A delivered message reaches `Alchemy.Session.handle_frame/2` as
`{:gmcp, %{message: message, data: data, supports: supports, supported: supported, core: core}}`.
`message` preserves the received name. `data` is `:absent` when no JSON text
follows the name, or `{:json, value}` for decoded JSON; `{:json, nil}` means
JSON `null`. `supports` is the updated map of lowercase package names to
versions (`"Char 1"` becomes `%{"char" => 1}`; an omitted version is `nil`).
`Core.Supports.Set` replaces the map, `.Add` merges entries, and `.Remove`
deletes by package. Package and Core names are compared case-insensitively.
At most 256 packages are stored; a Set or Add that exceeds the cap leaves the
map unchanged. `supported` reports whether a package prefix of the message
appears in that map, and `core` is `:hello`, `:set`, `:add`, `:remove`, or `nil`.

Call `AlchemyGmcp.send(conn, message, data \\ :absent)` from outside the
connection process to queue outbound GMCP. The matching builder is
`AlchemyGmcp.outbound(message, data \\ :absent)`. In a session's
`handle_frame/2`, get `{:ok, term} = AlchemyGmcp.outbound(message)` and return
`term` in the callback's output list; calling `send/3` there would call back
into the same connection process. Omit `data` for no JSON; pass `nil` for JSON
`null`. Outbound names need two or more dotted ASCII segments
(`Alchemy.Data.valid_name?/1`), and JSON data must be encodable by Elixir's
`JSON.encode!/1` as valid UTF-8. Invalid names or data return
`{:error, :invalid}`. While option 201 is disabled, `send/3` returns `:ok`
but queues no subnegotiation bytes.

`{:data, name, payload}` is a separate outbound term. While option 201 is on
and `Core.Supports` lists the package, the handler writes
`IAC SB 201 <name> <json> IAC SE`. Otherwise the term is unclaimed, no bytes
are written, and `push/2` returns `:ok`. See
[Structured data (envelope v1)](#structured-data-envelope-v1).

The live listener test reads its assigned `MUD_PORT` from the environment.
The plugin assigns no default port.

### MTTS

The `apps/alchemy_mtts` app provides the `:mtts` plugin and protocol-handler
key. It uses `AlchemyTelnet.QMethod` as a library; keep `:alchemy_telnet` in
`:plugins` so `:telnet_baseline` stays registered. MTTS is off by default.
Enable the app and its handler key in the runtime and listener configuration:

```elixir
config :alchemy_runtime, :plugins, [:alchemy_mtts, :alchemy_telnet]

config :alchemy_core, AlchemyCore.TcpListener,
  connection: [protocol_handlers: [:mtts, :telnet_baseline]]
```

The handler owns Telnet option 24 (TTYPE). It offers `DO 24`; after the peer
answers `WILL 24`, the server sends `SEND` and collects `IS` values. The cycle
ends when an `IS` repeats the last value. Four `SEND`s are allowed: a client
can report its name, terminal type and `MTTS <bitvector>`, then repeat the
last value to end the cycle. A client that does not repeat is stopped at the
fourth answer.

The completed cycle delivers one
`{:mtts, %{client_name, terminal_type, flags, bitvector, raw}}` frame. The
first two distinct `IS` values become `client_name` and `terminal_type`; the
third is parsed for the MTTS bitvector. `raw` contains each payload that did
not repeat the one before it, in order. Missing values are `nil`; if the third
value is missing or invalid, `flags` is `%{}` and `bitvector` is `nil`. The
twelve recognized flag bits are:

| Bit | Flag |
|----:|:-----|
| 1 | `:ansi` |
| 2 | `:vt100` |
| 4 | `:utf8` |
| 8 | `:colors_256` |
| 16 | `:mouse_tracking` |
| 32 | `:osc_color_palette` |
| 64 | `:screen_reader` |
| 128 | `:proxy` |
| 256 | `:truecolor` |
| 512 | `:mnes` |
| 1024 | `:mslp` |
| 2048 | `:ssl` |

Registering by key passes the registration's empty metadata, so the handler
uses its defaults. To set handler options, keep the `:mtts` key and add a direct
map entry that overlays it:

```elixir
config :alchemy_core, AlchemyCore.TcpListener,
  connection: [
    protocol_handlers: [:mtts, :telnet_baseline],
    handlers: [
      %{module: AlchemyTelnet.Handler, offer: [{:will, 3}, {:will, 0}]},
      %{module: AlchemyMtts.Handler, quiet_ms: 3_000}
    ]
  ]
```

The direct entry merges into the `:mtts` registration. Setting `handlers:`
replaces its default list, so repeat the Telnet handler map to keep its SGA and
BINARY offers.

The handler accepts `quiet_ms` (positive milliseconds, default `5_000`) and
`notify` (a pid, default `nil`). `notify` only applies when handler specs are
built at runtime, such as in tests.

With `notify` set, it sends `{:alchemy_mtts, :negotiated, event, q_state}`
after negotiation, `{:alchemy_mtts, :captured, raw}` after each distinct
value, and `{:alchemy_mtts, :closed, reason, result}` when the cycle closes.
The core handler hooks let MTTS emit a frame without claiming an event via
`decode/2` (`{:pass, frames, outs, state}`), return frames with negotiation
output via `negotiate/2` (`{:ok, state, outs, frames}`), and report an
unfinished cycle from optional `flush/1` on idle timeout. The shared callback
contract is documented in `Alchemy.Protocol.Handler`.

The frame arrives on a repeat or the fourth answer, immediately when the
peer refuses with `WONT 24` or does not answer the offer before its
negotiation timeout, or on the next line, subnegotiation or command the handler
sees after `quiet_ms` expires. Negotiation verbs do not close the quiet window,
and an event claimed by an earlier handler does not reach MTTS. An idle timeout
reports the frame through `flush/1`; a client disconnect before then does not
report it.

### MSLP

The `apps/alchemy_mlsp` app provides plugin id `:mlsp`, implementing MSLP
(Mud Server Link Protocol; the app name follows issue #15's spelling,
"MLSP"). It registers nothing and owns no Telnet option. MSLP is off by
default; enable it with:

```elixir
config :alchemy_runtime, :plugins, [:alchemy_mlsp, :alchemy_telnet]
```

It needs no `protocol_handlers` entry. `AlchemyMlsp.encode/1` accepts these
link forms:

| Link | Encoded bytes |
| --- | --- |
| `{:link, text}` | `ESC[4m` text `ESC[24m` |
| `{:send, text, command}` | `ESC]68;1;SEND;` command `BEL ESC[4m` text `ESC[24m` |
| `{:prompt, text, command}` | `ESC]68;1;PROMPT;` command `BEL ESC[4m` text `ESC[24m` |
| `{:menu, text, [{name, command}, ...]}` | `ESC]68;1;MENU;{name}{command}...` `BEL ESC[4m` text `ESC[24m` |

Here `ESC` is byte 27 and `BEL` is byte 7. Fields must be non-empty
binaries without NUL, BEL, ESC, CR or LF. Menu names and commands also cannot
contain `{` or `}`; menus need at least one pair. Invalid links return
`{:error, :invalid}`.

Use `AlchemyMlsp.outbound/1` in `handle_frame/2` and return its
`{:text, bytes}` term in the callback's message list. Use
`AlchemyMlsp.send/2` outside that callback to queue a link on a connection.
`AlchemyMlsp.supported?/1` reads the boolean `flags.mslp` from a
`{:mtts, result}` frame (or its result map); sending is not gated on this
check.

### MXP (option 91)

The `apps/alchemy_mxp` app provides the `:mxp` plugin and protocol-handler key.
MXP is off by default. Enable the app and its handler key in the runtime and
listener configuration:

```elixir
config :alchemy_runtime, :plugins, [:alchemy_mxp, :alchemy_telnet]

config :alchemy_core, AlchemyCore.TcpListener,
  connection: [protocol_handlers: [:mxp, :telnet_baseline]]
```

`:alchemy_mxp` depends on `:alchemy_telnet` for `AlchemyTelnet.QMethod`; keep
`:alchemy_telnet` in `:plugins` so `:telnet_baseline` stays registered. The
handler initially offers `WILL 91`. A client `DO 91` accepts MXP; the server
then sends the MXP start subnegotiation `IAC SB 91 IAC SE`
(`255, 250, 91, 255, 240`) and delivers `{:mxp, :active}` to the session. When
MXP becomes inactive, the session gets
`{:mxp, :inactive}`. These frames are returned through the four-tuple
`negotiate/2` hook, after negotiation output is queued. After a disable, the
client can send `DO 91` again on the same connection; the server replies
`WILL 91`, sends the start subnegotiation, and delivers a new active frame.

To send MXP output, return or push `{:mxp, mode, segments}` where `mode` is
`:open`, `:secure`, `:locked`, or `:reset`, and `segments` is an ordered list of
`{:markup, binary}` (trusted authored MXP) and `{:text, binary}` (literal text).
For example, `{:mxp, :secure, [{:markup, "<B>"}, {:text, player_name},
{:markup, "</B>"}]}`. Always put user-provided text in a `{:text, _}` segment:
the formatter removes ESC and escapes `&`, `<`, `>`, `"`, and `'` in open,
secure, and reset modes (`'` becomes `&apos;`).
Do not send user text as `{:markup, _}`. Plain `{:text, text}` output bypasses
this MXP escaping and can be interpreted by a client in open mode. When MXP is
inactive, tagged output has no mode bytes: markup is stripped to plain text and
text is passed through with ESC removed. Invalid MXP messages are not encoded.

Active output begins with `ESC[0z` for open, `ESC[1z` for secure, `ESC[2z` for
locked, or `ESC[3z` for reset. Modes 0, 1, and 2 last for the current line;
newline returns to the default, which starts open. Locked output reapplies
`ESC[2z` after each newline. `{:mxp, ...}` is its own output shape, not a
`{:prompt, ...}`; it does not receive an EOR marker. The listener port is
assigned through `MUD_PORT` as described above.

### Mud Client Compression Protocol (MCCP)

The `apps/alchemy_mccp` app is the `:mccp` plugin. It registers the `:mccp`
protocol handler, which owns MCCP2 (COMPRESS2, option 86) only. It is off by
default. Add the plugin app to the runtime plugin list and its registration
key to the listener's protocol handlers:

```elixir
config :alchemy_runtime, :plugins, [:alchemy_mccp, :alchemy_telnet]

config :alchemy_core, AlchemyCore.TcpListener,
  connection: [protocol_handlers: [:mccp, :telnet_baseline]]
```

`:alchemy_mccp` depends on `:alchemy_telnet`, and `:alchemy_telnet` must be on
the code path because the handler calls `AlchemyTelnet.QMethod`. Core does not
depend on `:alchemy_mccp`. The listener port comes from `MUD_PORT`. The plugin
publishes no port of its own.

The handler option `offer` defaults to `true`. Registering `:mccp` passes the
registration's empty metadata, so a connection offers `WILL 86` at startup.
To leave the MCCP offer off, keep the `:mccp` key and add a direct entry that
overlays it:

```elixir
config :alchemy_core, AlchemyCore.TcpListener,
  connection: [
    protocol_handlers: [:mccp, :telnet_baseline],
    handlers: [
      %{module: AlchemyTelnet.Handler, offer: [{:will, 3}, {:will, 0}]},
      %{module: AlchemyMccp.Handler, offer: false}
    ]
  ]
```

The direct entry merges into the `:mccp` registration. Setting `handlers:`
replaces its default list, so repeat the Telnet handler map to keep its SGA and
BINARY offers.

With that default offer, the client's `DO 86` accepts it and the server sends
only the raw start marker `IAC SB 86 IAC SE` (`255, 250, 86, 255, 240`). Core
queues the marker before it installs the transform, so the marker and every
earlier byte stay raw. A duplicate `DO 86` gets no reply. When the server's
side is off (`offer: false`, a refused or timed-out offer, or compression
already ended), a client `DO 86` is answered with `WILL 86` and then a new raw
marker, and a new zlib stream starts.

An unsolicited `WILL 86` is refused with `DONT 86` on every request. `WONT 86`
is ignored while the client's side is already off. A `DONT 86` that refuses
the pending offer sends nothing. An unanswered offer times out after
`negotiation_timeout_ms` and leaves the option off. Those paths do not open a
zlib stream.

Accepting `DO 86` opens one zlib stream on the connection process with
`:zlib.deflateInit/1` (the zlib wrapper). Each later non-empty write is
sync-flushed (`:zlib.deflate/3` with `:sync`) on that same stream, so a client
can inflate each chunk while the stream remains open. Core NVT-encodes text
and prompts before the transform. Negotiation and subnegotiation sent while
compression is on, including a `DONT 86` that refuses `WILL 86` and replies
from sibling handlers, travel on that stream. Inbound bytes stay on the normal
Telnet parser: `decode/2` and `encode/2` pass, and the plugin does not inflate
client data.

`DONT 86` while compression is on finishes the stream. The client receives the
zlib finish trailer raw, then one raw `WONT 86`, then raw output. The server
sends no new `WILL 86` by itself. The next `DO 86` is answered with `WILL 86`,
a new raw marker, and a new stream.

A graceful session stop delivers the trailer as well. Final session output is
written on the open stream first. Once the queue is idle, the connection
finishes the transform, writes the trailer, and closes the socket after that
write is sent. That finish clears the transform, so the following `terminate/2`
does not finish it again. Idle timeout, an oversized frame under the
`:disconnect` policy, output overflow, a peer close, and a transport error
call `OutputQueue.release_transform/1` from `terminate/2` and write no trailer.
Bytes already sync-flushed still inflate. Completing the zlib stream takes the
trailer. `AlchemyMccp.Deflate.finish/1` deflates with `:finish`, then calls
`:zlib.deflateEnd/1` and `:zlib.close/1`. A second call with `%{z: nil}`
returns an empty trailer and does not call zlib.

`finish/1` is an optional `Alchemy.Protocol.Transform` callback for any
outbound transform. It receives the last state and returns
`{trailer, new_state}`. `OutputQueue.set_transform/2` calls it once, on the
connection process, when removing or replacing an installed transform that
exports it. The trailer is written untransformed, ahead of later bytes. An
empty trailer writes nothing. A trailer larger than `:max_output_queue_bytes`
leaves the transform cleared, writes nothing, and the connection stops as a
slow client. `OutputQueue.release_transform/1` is that same finish with the
trailer discarded, and it does nothing when no transform is installed. A
module without `finish/1` is cleared with no trailer. Both connection
`terminate/2` clauses release the transform, including when the session
`terminate/2` raises.

Options 85 (MCCP1) and 87 (MCCP3) are unowned. Core answers every `DO` with
`WONT` and every `WILL` with `DONT`, and it records no state. While MCCP2 is
on, those refusals are part of the compressed stream.

## Plugins

Configure plugins as an explicit list of OTP application atoms. The committed
list is `[:alchemy_telnet]` in `config :alchemy_runtime, :plugins`. Setting
this list replaces the default: when adding a plugin to the default release,
keep `:alchemy_telnet` in the list to retain the baseline Telnet plugin. Each
application must be available on the release code path and set
`config :plugin_app, :plugin_manifest, MyPlugin.Manifest`. Core loads only
applications in this list; it does not scan modules or loaded applications. In
a release, `ALCHEMY_PLUGINS` replaces the committed list at boot without a
rebuild; see [`ALCHEMY_PLUGINS`](#alchemy_plugins). Changing the committed
list requires a release change. Hot loading into a running node is not
supported.

The manifest module implements `Alchemy.Plugin` and returns an
`Alchemy.Plugin.Manifest`. Its `contract_version` must equal
`Alchemy.Plugin.contract_version/0`. Declare commands with
`Alchemy.Command`; it records command metadata and requires the plugin module
to implement `run/2`:

```elixir
defmodule MyPlugin.Hello do
  use Alchemy.Command, name: :hello, verbs: ["hello", "hi"], syntax: "[name]"

  @impl true
  def run(_context, _args), do: :ok
end

defmodule MyPlugin.Manifest do
  @behaviour Alchemy.Plugin

  @impl true
  def manifest do
    %Alchemy.Plugin.Manifest{
      id: :my_plugin,
      version: "1.0.0",
      contract_version: Alchemy.Plugin.contract_version(),
      registrations: Alchemy.Command.registrations(:my_plugin, [MyPlugin.Hello])
    }
  end
end
```

To change the committed list, add the OTP app to runtime config:

```elixir
config :alchemy_runtime, :plugins, [:alchemy_telnet, :my_plugin]
```

`Alchemy.Plugin.Registration` supports `:protocol_handlers`, `:entity_types`,
`:components`, `:commands`, `:rulesets`, `:event_handlers`,
`:scheduled_systems`, and `:data_packages`. `:data_packages`, including the
case-insensitive `{:data_package_conflict, name, owners}` error, is documented
in [Structured data (envelope v1)](#structured-data-envelope-v1). Look up
an entry with `AlchemyCore.PluginRegistry.fetch(type, key)`; it returns
`{:ok, registration}` or `:error`. Startup validates dependencies and
contracts before the listener stage. Missing dependencies, dependency cycles,
duplicate plugin IDs or `{type, key}` entries, and contract mismatches stop
startup. Plugin child workers run under a per-plugin supervisor; exhausting
that supervisor's restart limit stops the plugin subtree without stopping core.

### Commands

Each command's `name` is a non-nil atom; its key is `{owner, name}`, and its
`verbs` are explicit, exact strings. Optional `syntax` defaults to `nil`,
`overrides` to `nil`, and `variant` to `false`. `overrides: {owner, name}`
wins only when that key is the sole other claimant and that owner is on the
declaring manifest's direct `requires` list. An override cannot settle a
verb between two commands of the same plugin. Three or more claimants need
`command_overrides` or `variant: true` on every claimant. All claimants may
instead declare `variant: true` to retain a shared verb as an ordered list.
Load order never selects a winner. Unresolved conflicts stop startup with
`{:verb_conflict, verb, claimants}` before the listener opens; malformed
command metadata also stops startup.

To choose a claimant at runtime, configure a map from verb strings to command
keys `{owner, name}`. The named command must already claim the verb. A
runtime choice cannot contradict a valid command-level override, and it
cannot name a claimant of a verb whose claimants are all `variant: true`.
That entry is
`{:command_override_conflict, verb, details}` and does not drop the other
variants. `details` includes the configured key and the variant keys.

```elixir
config :alchemy_runtime, :command_overrides, %{"look" => {:my_plugin, :look}}
```

This setting is read when the plugin supervisor starts. Commands currently
declare metadata only: parsing, alias expansion, guard evaluation, and
`run/2` dispatch are not implemented by this registration contract. See
[`Alchemy.Command`](apps/alchemy_core/lib/alchemy/command.ex),
[`Alchemy.Plugin`](apps/alchemy_core/lib/alchemy/plugin.ex), and
[`AlchemyCore.CommandVerbTable`](apps/alchemy_core/lib/alchemy_core/command_verb_table.ex)
for the implementation details and structured startup errors.

### Rulesets

A game plugin registers its ruleset module with type `:rulesets` and a key
matching the configured ruleset. The module implements `Alchemy.Ruleset`:

```elixir
%Alchemy.Plugin.Registration{
  type: :rulesets,
  key: :my_ruleset,
  owner: :my_game,
  module: MyGame.Ruleset,
  contract_version: Alchemy.Plugin.contract_version(),
  metadata: %{}
}
```

Configure ruleset selection in `config/config.exs`:

```elixir
config :alchemy_runtime, :game_features_enabled, false
config :alchemy_runtime, :ruleset, :open_legend
```

The defaults are `false` for `:game_features_enabled` and `:open_legend` for
`:ruleset`. Selection runs during plugin-supervisor startup, before the
listener starts. More than one `:rulesets` registration always stops boot.
With game features enabled, boot also fails if no ruleset is registered or
the single registration's key does not match `:ruleset`.

Call `AlchemyCore.Ruleset` for creation steps, character validation, derived
values, and intent resolution. The facade is pure: `resolve/3` returns
component change requests and events without applying or emitting them. Its
`active_version/0` reports the selected ruleset id, ruleset version, and content
version. `Alchemy.Ruleset.Resolution` also carries `traces`, the ordered dice
traces produced during resolution.

#### Deterministic dice and audited actions

Rulesets can use `Alchemy.Dice.roll/2` to resolve rolls without process-global
random state. Pass a request map (or `Alchemy.Dice.Request`) and an explicit
`Alchemy.Dice.Rng`; success returns `{roll, next_rng, trace}`. Thread `next_rng`
into a later roll when a sequence is needed. `Alchemy.Dice.Rng.seed/1` accepts
exactly 32 nonzero bytes; `Rng.new/0` creates a production seed. The current
generator is xoshiro256** version 1. The request's groups, modifiers, target,
and context are validated before drawing; see
[`Alchemy.Dice.Request`](apps/alchemy_core/lib/alchemy/dice/request.ex) for
limits. A die may explode at most 100 times; exceeding that bound returns an
error and no partial roll or trace. The trace records faces, kept dice,
explosions, modifiers, running totals, outcome, and request context.

To resolve and apply an action with an audit record, call
`AlchemyCore.Action.perform/3` with an intent, the snapshot used for resolution,
and options including a unique `:idempotency_key`:

```elixir
AlchemyCore.Action.perform(intent, snapshot,
  idempotency_key: "request-123",
  seed: <<1::little-64, 2::little-64, 3::little-64, 4::little-64>>
)
```

The seed option is optional; when omitted, a secure random seed is generated.
The action resolves first, then commits an `action_audits` row containing the
input needed to replay, RNG and ruleset versions, resolution, outcome, and
trace. Only after that insert succeeds does `apply/2` dispatch to the applying
entity. The entity handler remains responsible for applying change requests.
The row begins `unapplied`; it becomes `applied` when the entity handler
acknowledges the dispatch in memory. This status does not mean component state
was durably flushed.

An unapplied row with `dispatch_attempts > 0` is parked for reconciliation
(issue #22): `apply/2` returns `:needs_reconciliation` and will not dispatch it
again, because a failed or interrupted dispatch may already have been handled.
An already-applied key is idempotent and does not dispatch again. Replay with
`AlchemyCore.Action.replay/2` re-runs resolution from the stored intent,
snapshot, and seed without applying it. Replay proceeds only when both the
stored RNG algorithm/version and the active ruleset id, ruleset version, and
content version match the current implementations; otherwise it returns a
version-unavailable error. See [`AlchemyCore.Action`](apps/alchemy_core/lib/alchemy_core/action.ex),
[`AlchemyCore.ActionAudit`](apps/alchemy_core/lib/alchemy_core/action_audit.ex),
and [`AlchemyCore.Ruleset`](apps/alchemy_core/lib/alchemy_core/ruleset.ex).

### Web health endpoint

The `:alchemy_web` plugin serves an unauthenticated `GET /health` endpoint.
In a release, set `ALCHEMY_PLUGINS=alchemy_web` at boot. To keep baseline
Telnet too, set `ALCHEMY_PLUGINS=alchemy_web,alchemy_telnet`. See
[`ALCHEMY_PLUGINS`](#alchemy_plugins).

To change the committed default, add the app to `config/config.exs` and
rebuild the release:

```elixir
config :alchemy_runtime, :plugins, [:alchemy_web, :alchemy_telnet]
```

With `WEB_PORT` set to a valid port, start the application and probe it with:

```sh
curl -i "http://${WEB_BIND:-127.0.0.1}:$WEB_PORT/health"
```

The response is `200 OK`, has an `application/json` content type, and contains
`{"status":"ok"}`. `WEB_PORT` is required even in the test environment, where
the listener binds to an OS-assigned port instead. `WEB_BIND` defaults to
`127.0.0.1`.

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

## Tick scheduler and game loop

`AlchemyCore.TickScheduler` is the in-process game loop. It wakes on a fixed
monotonic interval and delivers one `:system_tick` event per eligible
scheduled system through the event bus. It runs one simulation shard
(`:default`) per VM; multi-node leadership and durable tick recovery are out
of scope.

### Cadence and options

The interval comes from `config :alchemy_core, AlchemyCore.TickScheduler,
interval_ms: 100`. `start_link/1` accepts these options:

| Option | Default | Behavior |
| --- | --- | --- |
| `:interval_ms` | the configured value, `100` | Positive integer tick interval. |
| `:clock` | `{AlchemyCore.TickScheduler.Clock.System, nil}` | `{module, state}` clock seam. |
| `:name` | `AlchemyCore.TickScheduler` | Registered name; `nil` starts an unnamed isolated instance. |
| `:dispatch_timeout_ms` | `5_000` | Positive timeout for one bus dispatch. |

A clock module implements `monotonic_ms/1` and `send_at/4` and receives the
same state for both. The production clock uses
`System.monotonic_time(:millisecond)` and
`Process.send_after(..., abs: true)`, so deadlines and payload times are
monotonic, never wall-clock. Each wakeup handles only its current timer token,
increments the tick number once, and anchors the next deadline to the previous
intended deadline. A late wakeup skips every missed global slot, reports them
once in skipped telemetry, and arms the first future slot; `game_time_ms`
advances over those slots so it can exceed `number * interval_ms` while tick
numbers stay contiguous.

Tests measure a real-timer mean over 100 ticks within ±30%. That is a CI
tolerance, not a per-tick service-level guarantee; virtual-clock deadlines
are exact.

### Events and scheduled systems

A tick event is an `Alchemy.Event` with `type: :system_tick`,
`schema_version: 1`, `source: {:tick_scheduler, :default}`, target
`{:scheduled_system, id}`, and payload:

| Key | Meaning |
| --- | --- |
| `number` | Tick number, starting at 1. |
| `game_time_ms` | Intended elapsed shard time in milliseconds. |
| `scheduled_at_ms` | Intended deadline in the clock's monotonic domain. |

A system with divisor `d` is eligible on tick `n` when `rem(n, d) == 0`.
Plugin manifests declare a system with a `:scheduled_systems` registration.
The metadata keys are `:every` (positive integer divisor, default `1`) and
`:config` (passed to `handle_event/2`, default `nil`); `module` must implement
`Alchemy.EventHandler`. For example:

```elixir
%Alchemy.Plugin.Registration{
  type: :scheduled_systems,
  key: :decay,
  owner: :my_plugin,
  module: MyPlugin.Decay,
  contract_version: Alchemy.Plugin.contract_version(),
  metadata: %{every: 10, config: %{rate: 1}}
}
```

Runtime systems use `AlchemyCore.TickScheduler.subscribe_system/2` with a
spec containing a unique `:id`, `:module`, positive `:divisor` (default `1`),
and optional `:config`; the same divisor is called `:every` in a manifest.
`unsubscribe_system/2` removes a runtime system. Both accept the registered
scheduler or an isolated instance. Only runtime systems can be unsubscribed;
plugin systems follow manifest activation. Until an unsubscribed id's bus
subscription has been removed, and its in-flight dispatch and any route
cleanup have finished, subscribing that id again returns
`{:error, {:draining, id}}`. While draining, the system gets no ticks
and emits no skipped events, completion lag, or `:system, :failed` telemetry.
A subscribe that loses a reservation race returns `{:error, :stale_reservation}`.
If another system owns the id, the bus is reconciled to that owner's
subscription; if no system owns it, the caller removes the subscription it
just installed, again holding the id until that removal is done.

### Skip and crash policy

Each system has at most one delivery in flight and no pending tick queue. An
eligible tick that cannot be delivered is withheld, never queued or replayed.
Skipped telemetry reports one of:

- `:busy` - the previous dispatch is still in flight;
- `:cleanup_pending` - its route is being cleaned up or a cleanup retry is
  outstanding;
- `:reconciling` - the scheduler is restoring its runtime bus subscriptions;
- `:dispatch_unavailable` - the dispatch supervisor cannot start a task.

Draining systems receive no ticks and emit none of these skipped events.

A non-eligible divisor tick has no outcome. Scheduler-generated pending
messages stay bounded by `3 + 2 * active_system_count`: one cadence timer, at
most one bus monitor notification and one bus-reconciliation retry, plus one
task result and one monitor slot per system. The bound excludes external API
calls.

Each dispatch and cleanup runs in a temporary task under
`AlchemyCore.TickScheduler.DispatchSupervisor`; a handler never runs in the
scheduler. A dispatch past `dispatch_timeout_ms`, or a dispatch task that dies
without a result, has its route stopped by a supervised cleanup task before
the system is idle again, so stale work cannot run behind a newer tick. A
failed teardown is retried every interval. A failed tick is not retried; the
failure is reported and other systems keep ticking while the scheduler stays
alive and keeps its numbering.

### Telemetry

| Event | Measurements | Metadata |
| --- | --- | --- |
| `[:alchemy, :tick_scheduler, :tick, :duration]` | `%{duration_ms: n}` | `%{shard: :default, tick_number: n}` |
| `[:alchemy, :tick_scheduler, :tick, :lag]` | `%{lag_ms: n}` | `%{shard: :default, tick_number: n}`, plus `system_id` for a dispatch completion |
| `[:alchemy, :tick_scheduler, :tick, :skipped]` | `%{count: n}` | `%{shard: :default, tick_number: n}`, plus `system_id` and `reason` for a withheld delivery |
| `[:alchemy, :tick_scheduler, :system, :failed]` | `%{count: 1}` | `%{shard: :default, tick_number: n, system_id: id, reason: reason}` |

Duration fires once per wakeup. Lag fires once per wakeup, including
`lag_ms: 0` when on time, and once per dispatch completion with `system_id`;
wakeup lag is `max(0, actual - intended)`, completion lag is `max(0,
completion - scheduled_at_ms)`. Skipped fires once per withheld eligible
delivery (`count` is 1) or once without `system_id` for missed global slots
(`count` is the number of slots). Failed covers a dispatch error, timeout, or
`:no_subscriber`. A system draining after unsubscribe emits no completion lag
or `:system, :failed` telemetry for its in-flight work.

The per-system lag event is emitted by the scheduler after it consumes the
task result and its `:DOWN`, finishes any route cleanup, and clears busy, so
it is also the "system is idle" signal.

### Bus restart and scheduler restart

If `AlchemyCore.EventBus.Subscriptions` restarts, the scheduler reconciles its
runtime subscriptions in one task at a time; runtime ticks are withheld as
`:reconciling` until they are restored. A runtime dispatch that finds no
handler reports `:no_subscriber` and triggers reconciliation. Plugin systems
are restored by `Subscriptions.init/1` from the plugin registry using the same
synthetic `:event_handlers` registrations; the scheduler never rewrites plugin
subscriptions.

A scheduler restart resets the tick number and game time, so the next tick is
number 1. Plugin systems are reloaded from the registry; runtime systems are
not restored. Tick persistence is out of scope and belongs with durable
delivery work (issue #22).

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
`alchemy_dev` and `alchemy_test`. It is safe to run again. Export `DB_PORT`,
`MUD_PORT`, and `WEB_PORT` before `mix test`; the test TCP and HTTP listeners
bind to port `0`, but the configuration still requires `MUD_PORT` and
`WEB_PORT`.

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
ALCHEMY_PLUGINS=alchemy_web _build/prod/rel/alchemy/bin/alchemy start
```

The release needs `DB_PORT`, `MUD_PORT`, and `WEB_PORT` in its environment;
`WEB_BIND` is optional and defaults to `127.0.0.1`. `ALCHEMY_PLUGINS` is
optional. This example starts the web plugin only; set
`ALCHEMY_PLUGINS=alchemy_web,alchemy_telnet` to keep baseline Telnet. Leave it
unset to use the committed list, which is `[:alchemy_telnet]`. See
[`ALCHEMY_PLUGINS`](#alchemy_plugins). It connects to `alchemy_dev` unless
`POSTGRES_DB` is set, and also accepts `DB_HOST`, `POSTGRES_USER`, and
`POSTGRES_PASSWORD` as described above.

### `ALCHEMY_PLUGINS`

`ALCHEMY_PLUGINS` is an optional boot-time override for the committed plugin
list. It applies whenever `MIX_ENV` is not `test`, so it affects `dev` and
`prod` boots alike. Under `MIX_ENV=test` it has no effect, and
`config/test.exs` keeps its empty plugin list.

When the variable is unset or empty (`ALCHEMY_PLUGINS=""`), nothing is
overridden. The committed list in `config/config.exs` stands; today that is
`[:alchemy_telnet]`, with its baseline Telnet handler.

A set value is a comma-separated list of application names. Segments are
trimmed and order is preserved. The parsed list replaces the committed list at
boot, so the release does not need a rebuild:

```sh
ALCHEMY_PLUGINS=alchemy_web _build/prod/rel/alchemy/bin/alchemy start
ALCHEMY_PLUGINS=alchemy_web,alchemy_telnet _build/prod/rel/alchemy/bin/alchemy start
```

The first example runs the web plugin only. The second runs the web plugin and
baseline Telnet. Each segment is an application name: lowercase letters,
digits, and underscores, starting with a letter. Each named application must
already be on the release code path. A blank or malformed segment raises at
boot, and the error names `ALCHEMY_PLUGINS`.

A set list that omits `alchemy_telnet` also clears the listener's
`protocol_handlers` and `handlers`. `MUD_PORT` still accepts connections, but
those connections do not use Telnet negotiation. A set list that includes
`alchemy_telnet` leaves the committed handler config in place.

## Structured data (envelope v1)

Plugins publish a structured fact as the transport-neutral term
`{:data, name, payload}` (`Alchemy.Data`). Telnet GMCP encodes that term
today. The web encoding of the same term is
`{"t":"data","p":<name>,"d":<payload>}`.
The web socket encoder arrives in W2. No `AlchemyWeb.GameSocket` and no `/ws`
route exist yet, so this tree does not accept these frames.

The WebSocket subprotocol is `alchemy.v1`. That name is the envelope version.
Each package also carries a positive integer version. Adding a field is not a
breaking change, and clients ignore unknown fields. W1 records the client's
package version from `Core.Supports` and delivers a term when that package is
listed. It does not compare the recorded version with the version on the
`:data_packages` registration, and it does not negotiate the highest common
version. Package publishers do that later (W9).

Server to client:

```json
{"t":"text","d":"You see a fountain."}
{"t":"prompt","d":"> "}
{"t":"data","p":"Room.Info","d":{"name":"Plaza","exits":["n","e"]}}
{"t":"input","mode":"secret"}
{"t":"error","code":"rate_limited"}
```

Client to server:

```json
{"t":"line","d":"look"}
{"t":"data","p":"Core.Supports.Set","d":["Room 1"]}
```

`p` is the message name, such as `"Room.Info"`, and `d` is the payload. GMCP
encodes the same term as `IAC SB 201 <name> <json> IAC SE`: the name, one
space, then JSON, inside subnegotiation 201. `0xFF` bytes in that body are
doubled. `:absent` sends the name with no JSON. `nil` is JSON `null`.

`name` must pass `Alchemy.Data.valid_name?/1`. The rule is two or more dotted
ASCII segments:

```
segment = [A-Za-z][A-Za-z0-9_]*
name    = segment ("." segment)+
```

`"Room.Info"` passes. `"Room"`, `"Room."`, `".Info"`, a space, invalid UTF-8,
and any non-binary do not. A registered package name uses
`Alchemy.Data.valid_package?/1`, the same segment one or more times (`"Room"`,
`"Char.Skills"`).

`Alchemy.Outbound.push/2` accepts `{:text, text}` and `{:data, name, payload}`.
On a Telnet connection, `AlchemyGmcp.Handler.encode/2` claims the data term
only when option 201 is on (the local side is `{:yes, _}`), `valid_name?/1`
accepts the name, `Core.Supports` lists the package, and the JSON body can be
built. Those checks run in that order on every push, so `Core.Supports.Set`,
`.Add`, and `.Remove` apply to the next push. A listed package covers a
message by case-insensitive prefix: `"Room 1"` covers `"Room.Info"`. The
stored value is the client's version, or `nil` when the client omitted one.
The 256-package cap is the one under [GMCP](#gmcp). If any check fails,
`encode/2` returns `:pass` and leaves the term unclaimed. When no handler
claims it, no bytes are written and `push/2` returns `:ok`. The connection
logs that drop at debug level, not warning. A receiver that cannot render a
data term does the same: it drops the term and returns `:ok`.

An outbound Notifier presentation with `message_type: :presentation` and
`schema_version: 1` accepts two payload shapes. A binary `"text"` value is
matched first and becomes `{:text, text}`. A map
`%{"package" => name, "data" => data}` becomes `{:data, name, data}` when
`Alchemy.Data.valid_name?/1` accepts `name`. Here `"package"` is the full
message name (`"Room.Info"`), not the bare package `"Room"`. `data` may be
any JSON term, including `null`. Any other shape, an invalid name, or a
missing `"data"` key is `{:error, :unsupported_presentation}`.

A plugin registers the package, not each message, as `:data_packages`. The
key is `{owner, name}`. Metadata holds `:name`, a positive integer
`:version`, and `:snapshot` of `{module, function}` where `function/1` is
exported. Startup checks that export and does not call it. Optional `:owner`
must equal the manifest id. Any other metadata key is rejected. A bad entry
fails startup with `{:invalid_data_package, detail}` before a listener opens.
`detail` is `{:invalid_key, key}`, `{:invalid_name, name}`,
`{:invalid_version, version}`, `{:invalid_snapshot, snapshot}`,
`{:snapshot_not_exported, {module, function, 1}}`, `{:owner_mismatch, owner}`,
`{:unknown_metadata_key, key}`, or `{:invalid_metadata, metadata}`.

An exact repeat of the key `{owner, name}` fails first as
`{:duplicate_key, :data_packages}`. `plugins` is `[owner, owner]` and `key`
is `{owner, name}`. Names that differ only by case are not that error. After
the duplicate-key check, package names are compared case-insensitively. Two
registrations whose names match ignoring case conflict even when they have
the same owner, so `"Room"` and `"room"` from one plugin conflict. The reason
is `{:data_package_conflict, name, owners}`. `name` keeps the first
registrant's spelling, in load order. `owners` has one entry per registration
in that same order. `plugins` and `key` on the error are `owners` and `name`.
There is no override.

See [`Alchemy.Data`](apps/alchemy_core/lib/alchemy/data.ex),
[`Alchemy.Outbound`](apps/alchemy_core/lib/alchemy/outbound.ex),
[`AlchemyGmcp.Handler`](apps/alchemy_gmcp/lib/alchemy_gmcp/handler.ex), and
[`Alchemy.Plugin.Registration`](apps/alchemy_core/lib/alchemy/plugin/registration.ex).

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
must be JSON-compatible maps. A presentation map
`%{"package" => name, "data" => data}` becomes the `{:data, name, data}` frame
in [Structured data (envelope v1)](#structured-data-envelope-v1).
The default receiver dispatches inbound commands to `EventBus`. For outbound
presentations, it looks up the session and incarnation in `SessionRoutes` and
calls the `Alchemy.Outbound.push/2` implementation recorded for that bound
pid. `SessionRoutes.bind/3` records `AlchemyCore.Connection` for a Telnet
connection; `bind/4` records a receiver module for other pid types. A custom
notifier receiver uses `deliver(%AlchemyCore.Notifier.Delivery{}, arg)` and
returns `:ok` only after acceptance, or `{:error, reason}`. The delivery struct
contains the stable `id`, `direction`, `route_key`, `sequence`,
`message_type`, `payload`, `schema_version`, `session_id`, and `incarnation`.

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

### CHARSET (option 42)

`apps/alchemy_charset` provides Telnet CHARSET (RFC 2066), option 42 only. Its
plugin id and protocol-handler registration key are both `:charset`. It uses
`AlchemyTelnet.QMethod` as a library; keep `:alchemy_telnet` in `:plugins` so
`:telnet_baseline` stays registered. CHARSET is off by default. Enable the app
and its handler key in the runtime and listener configuration:

```elixir
config :alchemy_runtime, :plugins, [:alchemy_charset, :alchemy_telnet]

config :alchemy_core, AlchemyCore.TcpListener,
  connection: [protocol_handlers: [:charset, :telnet_baseline]]
```

On connection, the handler offers `WILL 42` and then `DO 42`. When the peer
answers our `WILL` with `DO`, the server sends one CHARSET `REQUEST` listing
`UTF-8` then `US-ASCII`, separated by a space. It does not wait for the peer's
`WILL`; a `DONT` or a `WONT` before that `DO` means no request is sent. A
`WONT` after our `REQUEST` does not cancel it, and repeated positive
negotiation verbs are silent. Once the peer's `WILL` has been answered by our
`DO`, a peer `REQUEST` is handled even if our `WILL` is not yet enabled. If
both sides have a `REQUEST` outstanding, the server replies `REJECTED` to the
peer's request.

Completed exchanges produce session frames:

```elixir
{:charset, %{status: :agreed, name: "UTF-8"}}
{:charset, %{status: :rejected, name: nil}}
```

An agreed name is `"UTF-8"` or `"US-ASCII"`. Unknown means no `:agreed` frame
has arrived; no frame is emitted just to announce unknown, and a `:rejected`
frame leaves the last agreed name unchanged. When choosing from a peer's
`REQUEST`, names are compared without regard to case, the first supported
choice in the peer's list wins, and `ACCEPTED` echoes that token's spelling.
An inbound `ACCEPTED` for the server's request must match `"UTF-8"` or
`"US-ASCII"` byte for byte.

A leading `[TTABLE ]` marker (with its trailing space, case-insensitive) and
the version byte after it in a peer `REQUEST` indicate
willingness to receive a translation table; the charset list after them is
still processed normally. The handler answers `TTABLE-IS` with
`TTABLE-REJECTED`; if its own request is outstanding, this ends that exchange
with a `:rejected` frame and a later `ACCEPTED` is ignored. Unsolicited
`TTABLE-ACK`, `TTABLE-NAK`, and `TTABLE-REJECTED` receive no reply. Malformed
CHARSET bodies and unsolicited `ACCEPTED` or `REJECTED` produce no frame and
do not close the connection. The handler does not transcode session text.
Core's Telnet parser has already unescaped `IAC IAC` in a subnegotiation
before the plugin receives it.

Registering by key passes the registration's empty metadata, so the handler
sends no notifications. To set handler options, keep the `:charset` key and add
a direct map entry that overlays it:

```elixir
config :alchemy_core, AlchemyCore.TcpListener,
  connection: [
    protocol_handlers: [:charset, :telnet_baseline],
    handlers: [
      %{module: AlchemyTelnet.Handler, offer: [{:will, 3}, {:will, 0}]},
      %{module: AlchemyCharset.Handler, notify: pid}
    ]
  ]
```

The direct entry merges into the `:charset` registration. Setting `handlers:`
replaces its default list, so repeat the Telnet handler map to keep its SGA and
BINARY offers.

The handler accepts `notify` (a pid, default `nil`). `notify` only applies when
handler specs are built at runtime, such as in tests. With `notify` set, the
process receives `{:alchemy_charset, :negotiated, event, %{us: state, him:
state}}` after each option-42 negotiation verb that core forwards to the
handler, and after a negotiation timeout. Core does not forward a repeated
verb that would leave that side's state unchanged.
