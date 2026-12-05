# Plan: Socket server: fully pluggable telnet server
**Status:** Approved
**Task:** T3 Socket server: fully pluggable telnet server (#3)
**PRD:** GitHub issue #3@7ab32f4

## Global constraints

Source of truth: issue #3, the "Architecture proposal" comment on issue #28, and the `qa-plan.md` @ `7a5b7be`, which adds S14 (negotiation timeout, independent of the idle timer) and S15 (transform gate). This plan specifies both exactly, under "Connection process". S1–S15 are automated and not user-facing. No UX document, sign-off accounts, or `.maestro/signoff/*.local.json` are needed.

This task ships the production base Telnet parser and NVT encoder (`AlchemyCore.Telnet.*`), the connection pipeline, and the listener. It ships no real Telnet option implementation. GMCP, MCCP, MSDP and the like belong to #5. The only protocol handlers delivered here are test-only fixtures under `test/support`. Also out of scope: login and character selection (#17), command parsing, and the durable output queue (#4).

### Verified project facts

Checked on this worktree at `a9a198d`; these are facts about the current code, not proposals.

**Supervision tree**
- `AlchemyCore.TcpListener` is a placeholder `GenServer` that opens no socket. Its `init/1` raises unless `AlchemyCore.PluginSupervisor` is registered.
- `AlchemyCore.ConnectionSupervisor` is an empty `:one_for_one` `Supervisor`.
- The root supervisor starts ten children in a fixed order: `PluginSupervisor` 8th, `ConnectionSupervisor` 9th, `TcpListener` 10th. `supervision_order_test.exs` and `apps/alchemy_runtime/test/release_smoke_test.exs` assert those ten IDs.
- When plugin validation fails, `PluginSupervisor.init/1` exits with `{:shutdown, %PluginLoader.Error{}}`. Later root children never start, which is AC2's gate. A failed boot surfaces from `Application.ensure_all_started(:alchemy_core)` as `{:error, {:alchemy_core, {{:shutdown, {:failed_to_start_child, AlchemyCore.PluginSupervisor, _}}, _}}}` (`plugin_loader_contract_version_test.exs:20–23`).

**Plugin loader and fixtures**
- `PluginLoader.validate_registration/3` rejects a registration whose `owner` is not the manifest ID or whose `contract_version` is wrong.
- `TestFixtures.registration/5` and `TestFixtures.manifest/2` build valid structs.
- `:protocol_handlers` is one of the six registration types, and `PluginRegistry.fetch/2,3` reads it.

**Dependencies**
- `thousand_island` is not in `mix.lock`.
- `telemetry` 1.4.3 is present only as a transitive dependency.

**Configuration and test support**
- `.env.worktree` defines `MUD_PORT`.
- `config/runtime.exs` fails when `DB_PORT` is missing and has no default for it.
- `test/support` is compiled only when `MIX_ENV=test` (`apps/alchemy_core/mix.exs:19`).
- `AlchemyCore.TestPluginStartup.with_peer/2,3` boots a fresh `:peer` and copies the parent's application environment into it.

### Invariants

- Keep the ten root child IDs and their order.
- Keep `AlchemyCore.TcpListener` as the registered name of the listener's top process.
- Keep every T29 and T2 test green.
- Core has no compile-time dependency on protocol or game plugins.
- Protocol handler and session modules never call a transport or touch a socket.
- Only `AlchemyCore.Transport.ThousandIsland*` references `ThousandIsland`.
- Every optional callback is invoked only after `Code.ensure_loaded?(mod) and function_exported?(mod, name, arity)`. That covers `Alchemy.Protocol.Handler.output_transform/1` and `Alchemy.Session.terminate/2`.

### Commands and setup

Run from the umbrella root:
1. `bin/setup`.
2. `set -a; . ./.env.worktree; set +a; mix test`.
3. `MIX_ENV=test mix compile --warnings-as-errors`, so `test/support` is compiled too.
4. `mix format --check-formatted`.

`thousand_island` is fetched with `mix deps.get`, and the updated `mix.lock` is committed. That is the only setup asset. No manual setup is needed.

Tests bind port `0` and read the real port back with `AlchemyCore.TcpListener.port/1`. Only S2 and the release smoke test use the configured `MUD_PORT`. Never hard-code a port.

### Port configuration

`config/runtime.exs` reads `MUD_PORT` the same way it reads `DB_PORT`. It raises when the variable is missing, empty, not an integer, or outside 1..65535. It always stores the value as `config :alchemy_core, :mud_port, port`. It then sets the listener port in `config :alchemy_core, AlchemyCore.TcpListener`:
- In `:test`, `port: 0`, so the suite's own listener never takes `MUD_PORT`.
- Everywhere else, `port: mud_port`.

Config merges keyword lists, so `runtime.exs` adds `port` beside the `config.exs` keys and does not replace them. There is no port default anywhere in code. `TcpListener` uses `Keyword.fetch!` and always passes `port:` to Thousand Island, so Thousand Island's own default of 4000 can never apply.

Rejected: binding `MUD_PORT` in tests. The booted test application, the T2 peers and S2's peer would contend for one port. S2 also could not prove "no port opened" while the parent listened on it.

### Transport adapter boundary

`AlchemyCore.Transport` is a behaviour. A connection holds `%AlchemyCore.Transport.Handle{adapter: module, ref: reference, pid: pid, peer: term}`. It calls only `handle.adapter.send/2`, `ack/1` and `close/1`. It also monitors `handle.pid`.

```elixir
@callback child_spec(keyword) :: Supervisor.child_spec()   # opts: :port, :connection (keyword for Connection.start/2), :transport_options
@callback listener_port(pid) :: {:ok, :inet.port_number()} | {:error, term}
@callback send(Handle.t(), iodata) :: :ok   # async; completion arrives as a message
@callback ack(Handle.t()) :: :ok            # inbound chunk consumed; adapter may read the next one
@callback close(Handle.t()) :: :ok          # callable from any process; takes effect promptly
```

Each adapter sends these messages to the connection:
- `{:alchemy_transport, ref, {:data, binary}}`
- `{:alchemy_transport, ref, :sent}`
- `{:alchemy_transport, ref, {:error, reason}}`
- `{:alchemy_transport, ref, :closed}`

For each accepted socket, the adapter calls `AlchemyCore.Connection.start(handle, connection_opts)`. If `handle.pid` goes `:DOWN` (a handler crash or listener shutdown), the connection stops with `:normal`.

`AlchemyCore.Transport.ThousandIsland` targets Thousand Island 1.4.3. `child_spec/1` builds `{ThousandIsland, port: port, handler_module: ...Handler, handler_options: %{connection: opts}, read_timeout: :infinity, transport_options: transport_options}`. `port:` and `read_timeout: :infinity` are always passed: the default `read_timeout` of 60 000 ms would otherwise close idle clients before the connection's own idle timer. `transport_options` are `:gen_tcp` listen options. Thousand Island's TCP defaults (`send_timeout: 30_000`, `send_timeout_close: true`) apply unless configured. `listener_port/1` unwraps `ThousandIsland.listener_info(pid)`, which returns `{:ok, {ip, port}}`, to `{:ok, port}`.

`AlchemyCore.Transport.ThousandIsland.Handler` (`use ThousandIsland.Handler`) owns the socket:

| Callback | Behaviour |
|---|---|
| `handle_connection/2` | Calls `Connection.start/2`, monitors the connection, and returns `{:continue, state}`. |
| `handle_data/3` | Forwards the chunk. Blocks in a selective `receive` for `{:alchemy_ack, ref}` or the connection's `:DOWN`. On ack it returns `{:continue, state}`; on `:DOWN` it returns `{:close, state}`. While it blocks, TCP flow control throttles the client. |
| `handle_close/2`, `handle_error/3` | Send `:closed` to the connection. |
| `handle_info/2` | State is `{socket, user_state}`. Handles `{:alchemy_write, ref, iodata}` by calling the blocking `ThousandIsland.Socket.send/2`, then replying `:sent` or `{:error, reason}`. Handles connection `:DOWN` by closing the socket. Returns `{:noreply, {socket, user_state}, socket.read_timeout}`. |

`close/1` shuts the socket down directly, so it takes effect even while the handler is blocked in a send.

Rejected alternatives:
- Running the pipeline inside the handler process. Swapping the acceptor would then require rewriting connection logic, which violates AC9.
- Blocking `gen_tcp.send` from the connection process. A stalled client would block the very process that enforces the output-queue limit and the idle timer.
- Ranch now. Thousand Island is the #28 choice. The behaviour keeps a Ranch adapter possible later.

### Connection process

`AlchemyCore.ConnectionSupervisor` becomes a `DynamicSupervisor` (`:one_for_one`) under the same ID. `AlchemyCore.Connection` is a `GenServer` started under it with `restart: :temporary`, because a socket cannot be restarted. One connection process serializes everything for its socket: parser, negotiation, handler decode and encode, session callbacks, output queue, and timers.

Frozen API:

`Connection.start(handle, opts)` starts the process under `opts[:supervisor]`, falling back to `AlchemyCore.ConnectionSupervisor`. It returns `DynamicSupervisor.on_start_child()`.

`Connection.push(conn, message)` is a `GenServer.call`. It returns:
- `:ok` once the encoded bytes are in the output queue;
- `{:error, :slow_client}` when this push overflowed the queue (the reply is sent before the stop);
- `{:error, :closed}` when the process is already gone (the caller's `:exit` is caught).

Using a call keeps external producers from filling the mailbox ahead of the queue check. Output returned from session callbacks inside the process is appended directly.

`Connection.info(conn)` returns `%{queued_bytes: non_neg_integer, options: map, handlers: [module]}`, for tests and diagnostics.

Required opts. A missing one fails validation.

| Opt | Type |
|---|---|
| `:handlers` | list of `module \| {module, opts}` |
| `:session` | `module \| {module, opts}` |
| `:max_frame_bytes` | `pos_integer` |
| `:oversize_policy` | `:truncate \| :disconnect` |
| `:max_output_queue_bytes` | `pos_integer` |
| `:idle_timeout_ms` | `pos_integer` |
| `:negotiation_timeout_ms` | `pos_integer` |

**Inbound.** Each `{:data, bin}` chunk is handled in these steps:
1. `AlchemyCore.Telnet.Parser.feed/2` turns the chunk into events.
2. Option events go to the handler that owns that option. Core refuses unowned options: it answers `DO` with `WONT` and `WILL` with `DONT`. It never answers `WONT`/`DONT` for an option that is already off.
3. Line, subnegotiation and command events go to `handler.decode/2` in configured order. The first handler that returns `{:frames, ...}` wins. If every handler returns `{:pass, _}`, the frame is `{:line, bin}`.
4. Frames go to `session.handle_frame/2`.
5. The connection calls `adapter.ack/1`.

Any inbound chunk resets the idle timer, and nothing else does. Inbound chunks never reset, cancel or re-arm a pending negotiation timer; only a reply for that option cancels it. When the idle timer expires, the connection closes the transport and stops with `:normal`.

**Outbound.** Each presentation message goes to `handler.encode/2` in order, and the first `{:ok, iodata, state}` wins. If no handler encodes it:
- `{:text, iodata}` gets NVT encoding: `0xFF` doubled and `LF` turned into `CRLF`.
- Any other message is logged and dropped.

Then the active output transform is applied, if there is one. The bytes are appended to a bounded output queue with at most one write in flight.

If `queued_bytes` exceeds `max_output_queue_bytes`, counting the chunk that overflowed, the connection does the following, in order:
1. Emits `[:alchemy, :connection, :slow_client_disconnect]` exactly once. Measurements: `%{queued_bytes: n, limit_bytes: max_output_queue_bytes}`. Metadata: `%{connection: pid, connection_id: ref, peer: term, transport: adapter}`.
2. Calls `adapter.close/1`.
3. Stops with `{:shutdown, :slow_client}`.

Other stop reasons:
- A write `{:error, reason}` stops it with `{:shutdown, {:transport_error, reason}}`.
- A client close, or the handler going `:DOWN`, stops it with `:normal`.

These reasons keep slow or closed clients out of the crash log.

**Negotiation timeout (S14).** Handler `init/1` and `negotiate/2` may return offers (`{:will, opt}` or `{:do, opt}`). Sending an offer arms one timer per pending option, using `negotiation_timeout_ms`. A reply cancels it. If an offer is still unanswered when its timer fires:
- the option is marked refused;
- the owning handler receives `negotiate({:timeout, opt}, state)`;
- the connection stays open.

This timer is separate from the idle timer. It neither resets idle nor closes the socket.

**Transform gate (S15).** After each `negotiate/2` call, the connection does the following, in order:
1. Encodes and enqueues that call's own `negotiation_out`, untransformed.
2. Calls the optional `output_transform/1` (guarded).
3. If it returns `{module, tstate}`, sets it as the active transform for bytes enqueued from then on.

Bytes already queued, including the `WILL`/`DO` reply that agreed the option, are never transformed. Every later byte passes through `module.transform(iodata, tstate)`. This is the MCCP gate.

Rejected: supervising connections under Thousand Island's own connection supervisor. That would tie AC1/AC8 supervision to the acceptor library.

### Base Telnet parser and limits

`AlchemyCore.Telnet.Parser` is a pure, incremental core module, not a plugin. Every connection needs the same framing and memory bounds whatever protocol plugins are active.

API:
- `new(max_frame_bytes: n, oversize_policy: p)`
- `feed(parser, binary) :: {:ok, [event], parser} | {:disconnect, [event], parser}`

Events:
- `{:line, binary}`
- `{:will | :wont | :do | :dont, opt}`
- `{:subnegotiation, opt, binary}`
- `{:command, byte}`

Decoding rules:
- `IAC IAC` becomes data byte 255, including inside SB.
- `CR LF` and bare `LF` end a line. `CR NUL` becomes `CR`.
- State survives a split at any point: between `IAC` and its verb, between a verb and its option, inside SB, and between `CR` and `LF`.

The line buffer and the SB buffer are each capped at `max_frame_bytes`:
- `:truncate` keeps the first `max_frame_bytes` bytes and discards everything up to the terminator. The truncated frame is emitted only when the terminator (`CR LF`/`LF`, or `IAC SE` for SB) arrives. The connection stays open.
- `:disconnect` returns `{:disconnect, events_so_far, parser}` as soon as a buffer would pass the cap. No terminator is needed.

Retained partial data is `:binary.copy/1`'d, so the parser never holds references to large inbound chunks.

`AlchemyCore.Telnet.Encoder` provides `escape/1` and `command/2`.

### Protocol handler and session contracts

`Alchemy.Protocol.Handler` is the contract for `:protocol_handlers` registrations. The registration's `metadata` is passed to the handler's `init/1` as its opts.

```elixir
@callback options() :: [0..255]
@callback init(opts :: term) :: {:ok, state, [negotiation_out]}
@callback negotiate({:will | :wont | :do | :dont, byte} | {:timeout, byte}, state) :: {:ok, state, [negotiation_out]}
@callback decode({:line, binary} | {:subnegotiation, byte, binary} | {:command, byte}, state) :: {:frames, [frame :: term], state} | {:pass, state}
@callback encode(message :: term, state) :: {:ok, iodata, state} | :pass
@callback output_transform(state) :: nil | {module, term}    # @optional_callbacks
# negotiation_out :: {:will | :wont | :do | :dont, byte} | {:subnegotiation, byte, iodata}
```

`Alchemy.Protocol.Transform` has one callback: `transform(iodata, state) :: {iodata, state}`.

Option codes must be unique across a connection's active handlers. The listener rejects overlap at startup, naming both modules and the code.

`Alchemy.Session` is the contract #17 will implement:

```elixir
@callback init(%{connection: pid, peer: term, options: map}, opts :: term) :: {:ok, state, [message]} | {:stop, reason, [message]}
@callback handle_frame(frame :: term, state) :: {:ok, state, [message]} | {:stop, reason, state, [message]}
@callback terminate(reason, state) :: any    # @optional_callbacks
```

Returned messages are queued as output. On `{:stop, ...}` they are flushed before the close. `AlchemyCore.Session.Noop` discards frames and is the configured default until #17.

### Listener and configuration

`AlchemyCore.TcpListener` becomes a `Supervisor` registered as `AlchemyCore.TcpListener` (or as `opts[:name]`). It has exactly one child, `transport.child_spec/1`, whose child ID is the adapter module. `port(server \\ AlchemyCore.TcpListener)` finds that child and returns `adapter.listener_port(pid)`.

`start_link(opts)` deep-merges `opts` over `Application.get_env(:alchemy_core, AlchemyCore.TcpListener)` and then:
1. Raises unless `AlchemyCore.PluginSupervisor` is registered (the gate).
2. Resolves each `connection[:protocol_handlers]` key with `PluginRegistry.fetch(:protocol_handlers, key)` into `{registration.module, registration.metadata}`. A missing key fails startup with the key in the reason.
3. Appends any already-resolved `connection[:handlers]`. Tests use this to start extra port-0 listeners under `start_supervised`.
4. Rejects overlapping option codes.
5. Validates every required connection opt.
6. Starts the adapter.

Committed `config/config.exs`:

```elixir
config :alchemy_core, AlchemyCore.TcpListener,
  transport: AlchemyCore.Transport.ThousandIsland,
  transport_options: [],
  connection: [
    protocol_handlers: [],
    handlers: [],
    session: AlchemyCore.Session.Noop,
    max_frame_bytes: 4_096,
    oversize_policy: :truncate,
    max_output_queue_bytes: 262_144,
    idle_timeout_ms: 1_800_000,
    negotiation_timeout_ms: 5_000
  ]
```

The release smoke test must now export `MUD_PORT`. It asserts that a TCP connect to `MUD_PORT` succeeds, in place of its former "no listener sockets" assertions.

## Waves

The plan runs in five waves:
1. Task 1 writes the red contract and freezes the behaviour modules, so the suite compiles.
2. Two independent, file-disjoint tasks: dependencies (Task 2) and the pure parser (Task 3).
3. The connection process (Task 4).
4. The Thousand Island adapter and listener (Task 5).
5. Documentation (Task 6).

Waves 3–5 are sequential because each integrates the previous wave.

### Task 1. Freeze the contracts and write failing socket-server scenarios
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/lib/alchemy_core/transport.ex, apps/alchemy_core/lib/alchemy_core/transport/handle.ex, apps/alchemy_core/lib/alchemy/protocol/handler.ex, apps/alchemy_core/lib/alchemy/protocol/transform.ex, apps/alchemy_core/lib/alchemy/session.ex, apps/alchemy_core/lib/alchemy_core/session/noop.ex, apps/alchemy_core/test/support/test_transport.ex, apps/alchemy_core/test/support/protocol_fixtures.ex, apps/alchemy_core/test/support/pipeline_cases.ex, apps/alchemy_core/test/support/fixture_plugins.ex, apps/alchemy_core/test/support/plugin_startup.ex, apps/alchemy_core/test/connection_lifecycle_test.exs, apps/alchemy_core/test/listener_startup_gate_test.exs, apps/alchemy_core/test/protocol_pipeline_test.exs, apps/alchemy_core/test/telnet_fragmentation_test.exs, apps/alchemy_core/test/frame_size_limit_test.exs, apps/alchemy_core/test/backpressure_test.exs, apps/alchemy_core/test/idle_timeout_test.exs, apps/alchemy_core/test/connection_crash_isolation_test.exs, apps/alchemy_core/test/transport_adapter_swap_test.exs, apps/alchemy_core/test/connection_negotiation_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13, S14, S15

First, write the six frozen contract modules exactly as specified in Global constraints:
- the `AlchemyCore.Transport` behaviour and `Handle` struct, with message shapes documented;
- `Alchemy.Protocol.Handler`, with `output_transform/1` in `@optional_callbacks`;
- `Alchemy.Protocol.Transform`;
- `Alchemy.Session`, with `terminate/2` optional;
- `AlchemyCore.Session.Noop`.

Add no other `lib/` code. Support modules reference not-yet-existing functions (`AlchemyCore.Connection.*`, `AlchemyCore.TcpListener.start_link/1` and `port/1`, `AlchemyCore.Transport.ThousandIsland`) through `apply/3` or module variables. This lets `MIX_ENV=test mix compile --warnings-as-errors` pass. The new tests must then fail at runtime.

Support modules:

**`AlchemyCore.TestTransport`.** A distinct in-memory implementation of `AlchemyCore.Transport`; it never wraps Thousand Island.
- `connect(connection_opts)` starts a client process owned by the test, builds a `Handle` whose `pid` is that client, calls `Connection.start/2`, and returns the client.
- `write(client, bytes)` delivers `{:data, bytes}` and waits for the ack, so each call is one real chunk.
- `recv(client, timeout)`, `close(client)` and `await_closed(client, timeout)` cover reading, client close and server close.
- `stall(client)` withholds every later `:sent` reply, which simulates a client that has stopped reading.
- `child_spec/1` and `listener_port/1` are trivial.

**Fixtures (`protocol_fixtures.ex`).**

`AlchemyCore.TestProtocol.Line` (`Alchemy.Protocol.Handler`):
- Owns option 230 and accepts `DO 230` with `WILL 230`.
- Sends `{:negotiated, event}` to `opts[:notify]` when given; `init([])` must work.
- Decodes lines to `{:test_line, bin}` and raises on the line `"crash!"`.
- Encodes `{:echo, {:test_line, bin}}` as `"<<" <> bin <> ">>\r\n"`.
- Does not define `output_transform/1`.

`AlchemyCore.TestProtocol.Offer` (S14):
- Owns option 232 and offers `{:will, 232}` from `init/1`.
- Reports every `negotiate/2` event, including `{:timeout, 232}`, to `opts[:notify]`.

`AlchemyCore.TestProtocol.Gated` (S15):
- Owns option 231 and answers `DO 231` with `WILL 231`.
- After that, `output_transform/1` returns `{AlchemyCore.TestProtocol.Bracket, nil}`.
- `Bracket` implements `Alchemy.Protocol.Transform` by wrapping each chunk as `"[" <> chunk <> "]"`.

`AlchemyCore.TestSession`:
- `init/2` sends `{:session_started, conn}` to `opts[:notify]` and returns `{:ok, state, []}`.
- `handle_frame/2` sends `{:session_frame, conn, frame}` and returns `{:ok, state, []}`.

`AlchemyCore.TestEchoSession`:
- `init/2` returns `{:ok, state, []}`.
- `handle_frame/2` returns `{:ok, state, [{:echo, frame}]}`.

**Pipeline cases (`pipeline_cases.ex`).** `AlchemyCore.TestPipeline` exposes one driver API (`open/2`, `send_bytes/2`, `recv/2`, `await_closed/2`, `conn_pid/1`) over two drivers:
- `:tcp` starts a port-0 listener under `start_supervised` and talks to it with `:gen_tcp` (`nodelay: true`). The listener uses `connection: [handlers: [{TestProtocol.Line, notify: self()}], session: {TestSession, notify: self()}, ...]` and every required opt.
- `:test_transport` drives `TestTransport` with the same opts. It needs no sleeps between fragments.

The driver defaults:
- `idle_timeout_ms: 10_000`, far above any inter-byte delay;
- `negotiation_timeout_ms: 5_000`;
- `max_frame_bytes: 1_024`;
- `max_output_queue_bytes: 65_536`.

The module defines one shared case function for each of S3–S11, parameterized by driver.

**`fixture_plugins.ex`.** Add a `:protocol` fixture to `@modules` whose `manifest/0` is `TestFixtures.manifest(:protocol, registrations: [TestFixtures.registration(:protocol_handlers, :test_line, :protocol, AlchemyCore.TestProtocol.Line, [])])`.

**`plugin_startup.ex`.** Add `with_peer(configured, loaded, overrides, callback) when is_function(callback, 3)`, leaving the existing 2- and 3-arity clauses unchanged. `overrides` is a list of `{app, key, value}`. After `put_all_env` and before `ensure_all_started`, each value is deep-merged into the peer's existing value: keyword values merge recursively, so `connection:` keeps its sibling keys. Also add a peer-side helper that returns `AlchemyCore.TcpListener.port()`.

Scenario assertions:

| Id | Driver | Assertions |
|---|---|---|
| S1 | `:tcp` | Wait for `{:session_started, pid}`. Assert `pid` is in `DynamicSupervisor.which_children(AlchemyCore.ConnectionSupervisor)`. Monitor it, close the client, assert `{:DOWN, _, _, ^pid, :normal}`, and use `capture_log` to show no error report. |
| S2 | peer | Read `mud_port = Application.fetch_env!(:alchemy_core, :mud_port)` and assert it equals `String.to_integer(System.fetch_env!("MUD_PORT"))`. Precheck: bind and release `mud_port`, failing clearly if it is occupied. Call `with_peer([:missing], [:missing], [{:alchemy_core, AlchemyCore.TcpListener, [port: mud_port]}], cb)`, which deep-merges so `transport`/`connection` survive. Assert the result matches `{:error, {:alchemy_core, {{:shutdown, {:failed_to_start_child, AlchemyCore.PluginSupervisor, _}}, _}}}`, that `listener == nil`, and that `:gen_tcp.connect(~c"127.0.0.1", mud_port, [], 500) == {:error, :econnrefused}`. |
| S3 | `:tcp` (in-process) | Assert the exact `{:session_frame, _, {:test_line, "hello"}}`. With an echo listener (`TestEchoSession`), assert the exact `"<<hello>>\r\n"` bytes. |
| S3 | peer | Boot `with_peer([:protocol], [:protocol], [{:alchemy_core, AlchemyCore.TcpListener, [connection: [protocol_handlers: [:test_line], session: AlchemyCore.TestEchoSession]]}], cb)` with port 0 inherited. Connect from the parent to the port the peer reports, and assert `"hello\r\n"` returns `"<<hello>>\r\n"`. This is the end-to-end #2 registration proof. |
| S4–S6 | `:tcp` | Send one byte per `:gen_tcp.send` with a short sleep between sends. Assert the events, frames and bytes are identical to a single-write control. S6 also asserts no `{:negotiated, _}`. Kernel coalescing can let TCP pass even when reassembly is broken; the `:test_transport` run in S13 and Task 3's split-point tests are the authoritative proof. |
| S7 | `:tcp` | Use `oversize_policy: :truncate`. Stream a body of 128 × 8 KiB chunks of byte `0x41` only (no CR, LF or `0xFF`). After each chunk, `:erlang.garbage_collect(conn)`, then sample `:erlang.process_info(conn, [:memory, :binary])`. Assert the summed referenced binary size is ≤ `max_frame_bytes + 8_192 + 1_024`, and process memory is < 512 KiB, a ceiling a retained 1 MiB stream breaks. Then send `"\r\n"`. Assert exactly one frame, `{:test_line, bin}` with `byte_size(bin) == 1_024`, and that the socket is still open: a follow-up line round-trips. |
| S8 | `:tcp` | Use `oversize_policy: :disconnect` and the same `0x41`-only body. Sample with the same bounds until the server closes. Assert closure without ever sending CRLF. |
| S9 | `:test_transport` | `stall/1` the client. Attach a `:telemetry` handler to `[:alchemy, :connection, :slow_client_disconnect]`. Call `push(conn, {:text, <<0x41::size(16_384 * 8)>>})` in a loop until it returns `{:error, :slow_client}`, with an upper bound of 64 calls. Assert exactly one event with `queued_bytes > limit_bytes`, the matching `connection` pid, and `transport: AlchemyCore.TestTransport`. Assert the client observes closure. |
| S9 | `:tcp` | The client never calls `recv`. `transport_options: [send_timeout: 30_000]` is longer than the 10 s test bound, so a send timeout cannot pre-empt the queue limit. Push until `{:error, :slow_client}` (upper bound 4 096 pushes). Assert the same single event and that the socket is closed. |
| S10 | `:test_transport` and `:tcp` | Run the S9 slow client alongside a normal client that completes exactly 20 line round-trips before and after the slow one is torn down. Assert all 20 arrive and the normal client is never closed. |
| S11 | `:tcp` | Use `idle_timeout_ms: 300`. Record monotonic time at connect, send nothing, and await closure. Assert the elapsed time is between 300 ms and 1 300 ms. |
| S12 | `:tcp` | Use connections A and B on one port-0 listener with `TestProtocol.Line` and `TestSession`. Monitor A, then send `"crash!"` on A. Assert A's `:DOWN` reason is abnormal and no replacement child appears. Assert the `AlchemyCore.ConnectionSupervisor` and test-listener pids are unchanged and alive, and that B still round-trips. Capture the expected crash log. |
| S13 | `:test_transport` | Run the shared S3–S8 and S11 case functions unchanged. |
| S14 | `:test_transport` | Three cases in `connection_negotiation_test.exs`. Every case uses handlers `[{TestProtocol.Offer, notify: self()}]` and `TestSession`. The client never answers the offer. `t_offer` is the monotonic time when the client receives `IAC WILL 232`. **(1) Timeout, connection stays open:** `negotiation_timeout_ms: 200`, `idle_timeout_ms: 5_000`. Assert `{:negotiated, {:timeout, 232}}` arrives between 200 ms and 1 200 ms after `t_offer`. Assert the connection is still alive afterwards and that a line still round-trips. **(2) Inbound traffic does not reset or cancel the negotiation timer:** `negotiation_timeout_ms: 500`, `idle_timeout_ms: 5_000`. At about 400 ms after `t_offer`, send the line `"ping"`, which is not a negotiation reply, and record `t_ping` when its write is acked. First assert `t_ping - t_offer < 500`, so the ping really arrived while the offer was pending. Then assert `{:negotiated, {:timeout, 232}}` arrives between 500 ms and 800 ms after `t_offer`, and before `t_ping + 500`. A timer re-armed by the ping would fire at about 900 ms or later, and a cancelled one never fires. **(3) The negotiation timer does not reset the idle timer:** `negotiation_timeout_ms: 600`, `idle_timeout_ms: 1_500`. Right after `t_offer`, send one line, record `t_last` when its write is acked, and then send nothing. Assert `{:negotiated, {:timeout, 232}}` arrives between 600 ms and 1 100 ms after `t_offer`. Assert the server closes the connection between 1 500 ms and 1 950 ms after `t_last`. An idle timer reset by the negotiation timeout would close at about 2 100 ms or later. Each window allows at least 300 ms of scheduling lateness. The broken behaviour it rules out falls at least 100 ms past the window's upper edge. |
| S15 | `:test_transport` | Use handlers `[TestProtocol.Gated]` with `TestEchoSession`. Push `{:text, "a"}` and assert raw `"a"` arrives. Send `IAC DO 231` and assert raw `IAC WILL 231` arrives, not bracketed. Push `{:text, "b"}` and assert `"[b]"` arrives. Put this case in `connection_negotiation_test.exs`. |

Use `async: false` wherever global supervisors or telemetry are involved. Use no unbounded sleeps. Finish with `MIX_ENV=test mix compile --warnings-as-errors` passing, and every new test file failing.

### Task 2. Add the Thousand Island and telemetry dependencies
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/mix.exs, mix.lock
**Covers:** S1, S9

Add `{:thousand_island, "~> 1.4"}` and an explicit `{:telemetry, "~> 1.0"}` to the `alchemy_core` deps. Run `mix deps.get` and commit `mix.lock`. Confirm the resolved `thousand_island` is 1.4.x (written against 1.4.3) and that `MIX_ENV=test mix compile --warnings-as-errors` still passes. Add no code.

### Task 3. Implement the base Telnet parser and encoder
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy_core/telnet/parser.ex, apps/alchemy_core/lib/alchemy_core/telnet/encoder.ex, apps/alchemy_core/test/telnet_parser_test.exs
**Covers:** S4, S5, S6, S7, S8

Implement the pure `AlchemyCore.Telnet.Parser` and `AlchemyCore.Telnet.Encoder` from "Base Telnet parser and limits". They must have no process, transport or plugin dependencies.

In `telnet_parser_test.exs`, add unit tests that feed every split point of each of these inputs and assert events identical to the unsplit feed:
- `IAC DO opt`
- `IAC SB opt ... IAC IAC ... IAC SE`
- `text CR LF`
- `text 255 255 text CR LF`
- `CR NUL`

Also test:
- both oversize policies on the line buffer and the SB buffer, with truncation emitting only at the terminator;
- the retained-binary bound: after a feed of a large `0x41` chunk, `:binary.referenced_byte_size/1` of the parser's buffer is ≤ `max_frame_bytes`.

The socket-level S4–S8 tests stay red until Task 4.

### Task 4. Build the connection process and dynamic connection supervisor
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2, 3
**Files:** apps/alchemy_core/lib/alchemy_core/connection.ex, apps/alchemy_core/lib/alchemy_core/connection/negotiation.ex, apps/alchemy_core/lib/alchemy_core/connection/output_queue.ex, apps/alchemy_core/lib/alchemy_core/connection_supervisor.ex
**Covers:** S3, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13, S14, S15

Convert `ConnectionSupervisor` to a `DynamicSupervisor`, keeping its name and child ID.

Implement `AlchemyCore.Connection` exactly as specified in "Connection process":
- opt validation;
- the inbound and outbound paths and handler dispatch;
- session callbacks, with `terminate/2` guarded;
- `push/2` as a call with the specified replies;
- monitoring `handle.pid`;
- the idle timer;
- the `:normal` and `{:shutdown, _}` stop reasons.

`negotiation.ex` holds RFC 1143-style loop avoidance, the per-option timers (S14), and the transform gate with its ordering and guarded `output_transform/1` call (S15). `output_queue.ex` holds the bounded queue (one write in flight, overflow counted) and the single slow-client telemetry emission.

Reference transports only through `handle.adapter`. Ack each inbound chunk only after it has been processed. Never block on the transport.

Run `MIX_ENV=test mix compile --warnings-as-errors`. Then run `transport_adapter_swap_test.exs`, `connection_negotiation_test.exs`, and the `:test_transport` cases of `backpressure_test.exs`; all must be green. Do not edit Task 1's tests. The `:tcp` cases stay red until Task 5.

### Task 5. Add the Thousand Island adapter and the gated listener
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 1, 2, 4
**Files:** apps/alchemy_core/lib/alchemy_core/transport/thousand_island.ex, apps/alchemy_core/lib/alchemy_core/transport/thousand_island/handler.ex, apps/alchemy_core/lib/alchemy_core/tcp_listener.ex, config/config.exs, config/runtime.exs, apps/alchemy_runtime/test/release_smoke_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12

Implement `AlchemyCore.Transport.ThousandIsland` and its handler using the 1.4.3 shapes in "Transport adapter boundary":
- always pass `port:` and `read_timeout: :infinity`;
- `listener_port/1` unwraps `{:ok, {ip, port}}`;
- `handle_data/3` does the selective-receive ack, then returns `{:continue, state}`;
- `handle_close/2` and `handle_error/3` send `:closed`;
- `handle_info/2` handles writes and connection `:DOWN`, with `{socket, user_state}` state and a `socket.read_timeout` return;
- `close/1` is callable from any process.

Rewrite `AlchemyCore.TcpListener` as described in "Listener and configuration":
- a registered `Supervisor` with the plugin-gate check;
- deep-merged opts;
- registry key resolution plus resolved `handlers`;
- the overlap check and opt validation;
- `port/1`.

Add the committed `config.exs` block and the `MUD_PORT` handling in `runtime.exs` (required in every env, `0` in `:test`).

Update `release_smoke_test.exs`:
- pass `MUD_PORT` from the environment;
- keep `listener_alive` and the ten child IDs;
- replace `listener_ports == 0` / `listener_sockets == 0` with a successful `:gen_tcp.connect` to `MUD_PORT` while the release runs.

Confirm the T2 peer tests still pass, since they inherit `port: 0`. Run `set -a; . ./.env.worktree; set +a; mix test`, `MIX_ENV=test mix compile --warnings-as-errors` and `mix format`. All of S1–S15 and every T29/T2 test must pass.

### Task 6. Document the socket server
**Role:** tech-writer
**Tier:** pool
**Wave:** 5
**Depends on:** 2, 3, 4, 5
**Files:** README.md
**Covers:** S2, S3, S9

Update `README.md` to:
- remove the "listener is a placeholder" wording;
- document `MUD_PORT`: required, no default, bound to `0` under `mix test`;
- state that no port opens if plugin registration fails;
- describe the transport adapter boundary and swapping `transport`;
- give a short `Alchemy.Protocol.Handler` example, registered as `:protocol_handlers` and enabled with `connection: [protocol_handlers: [...]]`, including the negotiation timeout and the post-negotiation transform gate;
- describe the `Alchemy.Session` behaviour, which #17 implements;
- describe every connection limit and the oversize policies;
- document `[:alchemy, :connection, :slow_client_disconnect]` with its measurements and metadata.

Do not touch code or tests.
