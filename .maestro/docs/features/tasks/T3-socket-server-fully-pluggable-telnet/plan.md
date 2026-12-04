# Plan: Socket server: fully pluggable telnet server
**Status:** Draft
**Task:** T3 Socket server: fully pluggable telnet server (#3)
**PRD:** GitHub issue #3@7ab32f4

## Global constraints

Source of truth: issue #3, the "Architecture proposal" comment on issue #28, and the approved `qa-plan.md` @ `a9a198d`. S1–S13 are automated and not user-facing, so this task needs no UX document, sign-off accounts, or `.maestro/signoff/*.local.json`. Out of scope: real Telnet option implementations (GMCP, MCCP, MSDP, ...; #5), login and character selection (#17), command parsing, and the durable output queue (#4). The only protocol this task ships is a test-only line protocol under `test/support`.

Verified on this worktree at `a9a198d` (project facts, not proposals):
- `AlchemyCore.TcpListener` is a placeholder `GenServer` that opens no socket. Its `init/1` raises unless `AlchemyCore.PluginSupervisor` is registered.
- `AlchemyCore.ConnectionSupervisor` is an empty `:one_for_one` `Supervisor`.
- The root supervisor starts ten children in a fixed order, with `PluginSupervisor` 8th, `ConnectionSupervisor` 9th, and `TcpListener` 10th. `supervision_order_test.exs` and `apps/alchemy_runtime/test/release_smoke_test.exs` assert those ten IDs.
- If plugin validation fails, `PluginSupervisor.init/1` exits with `{:shutdown, %PluginLoader.Error{}}`, so later root children never start. That behavior already provides AC2's gate.
- `:protocol_handlers` is one of the six registration types, and `PluginRegistry.fetch/2,3` reads it.
- `thousand_island` is not in `mix.lock`. `telemetry` 1.4.3 is present only as a transitive dependency.
- `.env.worktree` defines `MUD_PORT`. `config/runtime.exs` already fails when `DB_PORT` is missing and has no default for it.
- `test/support` is already in the `:test` `elixirc_paths`.
- `AlchemyCore.TestPluginStartup.with_peer/2,3` boots a fresh `:peer` and copies the parent's application environment into it.

Preserve these invariants:
- Keep the ten root child IDs and their order.
- Keep `AlchemyCore.TcpListener` as the registered name of the listener's top process.
- Keep every T29/T2 test green.
- Core code must not depend at compile time on any protocol or game plugin.
- Protocol handler and session modules must never call a transport module or touch a socket.
- Only `AlchemyCore.Transport.*` modules may reference `ThousandIsland`.

Run commands from the umbrella root: run `bin/setup`, then `set -a; . ./.env.worktree; set +a; mix test`. Also run `mix compile --warnings-as-errors` and `mix format --check-formatted`. Fetch `thousand_island` with `mix deps.get` and commit the updated `mix.lock`; that is the only setup asset, so no manual setup is needed. Tests bind port `0` and read the real port back with `AlchemyCore.TcpListener.port/1`. Only S2 (and the release smoke test) use the configured `MUD_PORT`. Never hard-code a port.

### Port configuration

`config/runtime.exs` reads `MUD_PORT` the same way it reads `DB_PORT`: it raises when the variable is missing, empty, non-integer, or outside 1..65535. It always stores the result as `config :alchemy_core, :mud_port, port`. In `:test` it sets `config :alchemy_core, AlchemyCore.TcpListener, port: 0`, so the suite's own listener never takes `MUD_PORT`. In every other env it sets `port: mud_port`. No code path contains a port default. `TcpListener` calls `Keyword.fetch!` on the port and fails to start when it is absent.

Rejected: binding `MUD_PORT` in tests. The booted test application, T2's peers, and S2's peer would all contend for one port, and S2 could never prove "no port opened" while the parent was listening on it.

### Transport adapter boundary

`AlchemyCore.Transport` is a behaviour. A connection receives an opaque `%AlchemyCore.Transport.Handle{adapter: module, ref: reference, pid: pid, peer: term}` and calls only `handle.adapter.send/2`, `ack/1`, and `close/1`.

```elixir
@callback child_spec(keyword) :: Supervisor.child_spec()   # opts: :port, :connection (keyword passed to Connection.start/2), :transport_options
@callback listener_port(pid) :: {:ok, :inet.port_number()} | {:error, term}
@callback send(Handle.t(), iodata) :: :ok   # async; completion arrives as a message
@callback ack(Handle.t()) :: :ok            # inbound chunk consumed; adapter may read the next one
@callback close(Handle.t()) :: :ok          # must take effect within the adapter's send timeout
```

Each adapter delivers these messages to the connection process: `{:alchemy_transport, ref, {:data, binary}}`, `{:alchemy_transport, ref, :sent}`, `{:alchemy_transport, ref, {:error, reason}}`, and `{:alchemy_transport, ref, :closed}`. For each accepted socket, the adapter calls `AlchemyCore.Connection.start(handle, connection_opts)`. That call starts the connection process.

`AlchemyCore.Transport.ThousandIsland` is the production adapter. Its handler process owns the socket and runs with Thousand Island `read_timeout: :infinity`, because idle timeout belongs to the connection process.
- **Accept:** in `handle_connection` the handler starts the connection process and monitors it.
- **Inbound:** in `handle_data` the handler forwards the chunk to the connection process. It then blocks in a selective `receive` until it gets either `{:alchemy_ack, ref}` or the connection's `:DOWN`. While it blocks, TCP flow control pushes back on the client.
- **Outbound:** writes arrive as messages to the handler, which performs a blocking `ThousandIsland.Socket.send/2` bounded by `send_timeout`. After each write it replies `:sent` or `{:error, reason}` to the connection process. Because writes go through the handler, the connection process itself never blocks on a slow socket.
- **Close:** `close/1` shuts the socket down directly, from any process.
- **Teardown:** if the connection process goes `:DOWN`, the handler closes the socket. If the client closes, the handler sends `:closed`.

The adapter forwards `transport_options` (including `send_timeout`) to Thousand Island.

Rejected:
- Running the pipeline inside the Thousand Island handler process. Swapping the acceptor would then require rewriting connection logic, which breaks AC9.
- Writing from the connection process with a blocking `gen_tcp.send`. A stalled client would block the very process that has to enforce the output-queue limit and the idle timer.
- Ranch for now. Thousand Island is the #28 choice, and the behaviour keeps Ranch available as a later adapter.

### Connection process

`AlchemyCore.ConnectionSupervisor` becomes a `DynamicSupervisor` (`:one_for_one`) under the same ID. `AlchemyCore.Connection` is a `GenServer` started under it with `restart: :temporary`, because a socket cannot be restarted. One connection process serializes everything for its socket: the parser, negotiation, handler decode and encode, session callbacks, the output queue, and timers. Frozen API:

- `Connection.start(handle, opts) :: DynamicSupervisor.on_start_child()` starts the process under `opts[:supervisor]`, falling back to `AlchemyCore.ConnectionSupervisor`.
- `Connection.push(conn, message) :: :ok` casts a presentation message for output.
- `Connection.info(conn) :: %{queued_bytes: non_neg_integer, options: map, handlers: [module]}` exists for tests and diagnostics.
- Each opt below is required, and validation fails if it is missing. Values come from app env through the listener, or from tests that start a listener or `TestTransport` directly:
  - `:handlers` — a list of `module | {module, opts}`.
  - `:session` — `module | {module, opts}`.
  - `:max_frame_bytes` — `pos_integer`.
  - `:oversize_policy` — `:truncate | :disconnect`.
  - `:max_output_queue_bytes` — `pos_integer`.
  - `:idle_timeout_ms` — `pos_integer`.
  - `:negotiation_timeout_ms` — `pos_integer`.

**Inbound path.** Each `{:data, bin}` chunk goes through these steps:
1. `AlchemyCore.Telnet.Parser.feed/2` turns the chunk into events.
2. Each option event goes to the handler that owns that option. Core refuses options no active handler owns: it answers `DO` with `WONT` and `WILL` with `DONT`, and never answers `WONT`/`DONT` for an option that is already off. This avoids negotiation loops.
3. Each `{:line, bin}`, subnegotiation, or command event goes to `handler.decode/2` in configured order. The first handler that returns `{:frames, ...}` wins. If every handler returns `{:pass, _}`, the line becomes the frame `{:line, bin}`.
4. Each frame goes to `session.handle_frame/2`.
5. The connection process calls `adapter.ack/1`.

Any inbound chunk resets the idle timer. When the timer expires, the connection closes the transport and stops with `:normal`.

**Outbound path.** Each presentation message goes to `handler.encode/2` in order, and the first `{:ok, iodata, state}` wins. Otherwise, `{:text, iodata}` gets core NVT encoding: `0xFF` is doubled, and `LF` becomes `CRLF`. Any other unencodable message is logged and dropped. Next, the active output transform is applied, if one exists. The bytes are then appended to a bounded output queue, which has at most one write in flight. If `queued_bytes` exceeds `max_output_queue_bytes`, the connection process does the following, in order:
1. Emits `[:alchemy, :connection, :slow_client_disconnect]` exactly once. Measurements are `%{queued_bytes: n, limit_bytes: max_output_queue_bytes}`. Metadata is `%{connection: pid, connection_id: ref, peer: term, transport: adapter}`.
2. Calls `adapter.close/1`.
3. Stops with `{:shutdown, :slow_client}`.

An `{:error, reason}` write result stops the process with `{:shutdown, {:transport_error, reason}}`. The `{:shutdown, _}` and `:normal` exit reasons keep slow or closed clients out of the crash log. A client close stops the process with `:normal`.

**Negotiation.** Handler `init/1` may return initial offers, such as `{:will, opt}` or `{:do, opt}`. The connection process sends them and arms one timer per pending option, using `negotiation_timeout_ms`. If an option gets no reply before its timer fires, it is marked refused, and the owning handler receives `negotiate({:timeout, opt}, state)`. After every `negotiate/2` call, the connection process calls the optional `output_transform/1`. Once that call returns `{module, tstate}`, every subsequent output byte passes through `module.transform(iodata, tstate)`. Bytes queued before that point are never transformed. This is the MCCP gate.

Rejected: putting the connection process under Thousand Island's own connection supervisor. That would tie AC1/AC8 supervision to the acceptor library.

### Base Telnet parser and limits

`AlchemyCore.Telnet.Parser` is a pure, incremental core module, not a plugin. Every connection needs the same framing and memory bounds whichever protocol plugins are active, so this keeps AC4 and AC5 independent of #5.

- **API:** `new(max_frame_bytes: n, oversize_policy: p)` and `feed(parser, binary) :: {:ok, [event], parser} | {:disconnect, [event], parser}`.
- **Events:** `{:line, binary}`, `{:will | :wont | :do | :dont, opt}`, `{:subnegotiation, opt, binary}`, and `{:command, byte}`.
- **Escapes and line endings:** `IAC IAC` becomes the single data byte 255, including inside SB. `CR LF` and bare `LF` end a line, and `CR NUL` becomes `CR`.
- **Fragmented input:** the parser keeps state across chunks anywhere, including between `IAC` and its verb, between a verb and its option, and between `CR` and `LF`.
- **Oversize frames:** the line buffer and the SB buffer are each capped at `max_frame_bytes`. With `:truncate`, the parser keeps the first `max_frame_bytes` bytes, discards everything up to the terminator, and then emits the truncated frame. With `:disconnect`, it returns `{:disconnect, events_so_far, parser}` as soon as a buffer would exceed the cap.
- **Memory:** retained partial data is `:binary.copy/1`'d so the parser never holds references to large inbound chunks. This invariant is what makes S7/S8's memory assertion meaningful.

`AlchemyCore.Telnet.Encoder` provides `escape/1` and `command/2`, the latter producing bytes such as `<<255, 251, opt>>`.

### Protocol handler and session contracts

`Alchemy.Protocol.Handler` is the registration contract for `:protocol_handlers`. Registrations point at modules implementing it, and the registration `metadata` becomes the handler's `init/1` opts.

```elixir
@callback options() :: [0..255]
@callback init(opts :: term) :: {:ok, state, [negotiation_out]}
@callback negotiate({:will | :wont | :do | :dont, byte} | {:timeout, byte}, state) :: {:ok, state, [negotiation_out]}
@callback decode({:line, binary} | {:subnegotiation, byte, binary} | {:command, byte}, state) :: {:frames, [frame :: term], state} | {:pass, state}
@callback encode(message :: term, state) :: {:ok, iodata, state} | :pass
@callback output_transform(state) :: nil | {module, term}    # optional
# negotiation_out :: {:will | :wont | :do | :dont, byte} | {:subnegotiation, byte, iodata}
```

Option codes must be unique across a connection's active handlers. The listener rejects any overlap at startup, naming both modules and the option code.

`Alchemy.Session` is the behaviour that #17 will implement for authentication and character selection:

```elixir
@callback init(%{connection: pid, peer: term, options: map}, opts :: term) :: {:ok, state, [message]} | {:stop, reason, [message]}
@callback handle_frame(frame :: term, state) :: {:ok, state, [message]} | {:stop, reason, state, [message]}
@callback terminate(reason, state) :: any    # optional
```

Returned messages are queued as output, and `{:stop, ...}` flushes them before closing. `AlchemyCore.Session.Noop` discards frames and is the configured default until #17.

### Listener and configuration

`AlchemyCore.TcpListener` becomes a `Supervisor` registered as `AlchemyCore.TcpListener`, with exactly one child: `transport.child_spec/1`, whose child ID is the adapter module. `port(server \\ AlchemyCore.TcpListener)` returns `{:ok, port}` through `adapter.listener_port/1`.

`start_link(opts)` merges `opts` over `Application.get_env(:alchemy_core, AlchemyCore.TcpListener)` and does the following:
1. Raises unless `AlchemyCore.PluginSupervisor` is registered. This keeps the existing gate.
2. Resolves each key in the connection's `:protocol_handlers` with `PluginRegistry.fetch(:protocol_handlers, key, table)`. A missing key fails startup with that key in the reason.
3. Rejects overlapping option codes.
4. Validates every required connection opt.
5. Starts the adapter.

Tests may pass already-resolved `connection: [handlers: [...]]` along with `name:` and `port: 0` to start extra listeners under `start_supervised`.

Committed `config/config.exs`:

```elixir
config :alchemy_core, AlchemyCore.TcpListener,
  transport: AlchemyCore.Transport.ThousandIsland,
  transport_options: [send_timeout: 5_000],
  connection: [
    protocol_handlers: [],
    session: AlchemyCore.Session.Noop,
    max_frame_bytes: 4_096,
    oversize_policy: :truncate,
    max_output_queue_bytes: 262_144,
    idle_timeout_ms: 1_800_000,
    negotiation_timeout_ms: 5_000
  ]
```

`runtime.exs` only adds `port`. The release smoke test must now export `MUD_PORT`. It asserts a TCP connect to `MUD_PORT` succeeds, which replaces its former "no listener sockets" assertions.

## Waves

Five waves. Wave 1 writes the red contract. Wave 2 runs two independent, file-disjoint tasks: the frozen behaviours plus the dependency, and the pure parser. Waves 3–5 are sequential because each one integrates the previous wave's modules.

### Task 1. Write failing socket-server scenarios and fixtures
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/support/test_transport.ex, apps/alchemy_core/test/support/protocol_fixtures.ex, apps/alchemy_core/test/support/pipeline_cases.ex, apps/alchemy_core/test/support/fixture_plugins.ex, apps/alchemy_core/test/support/plugin_startup.ex, apps/alchemy_core/test/connection_lifecycle_test.exs, apps/alchemy_core/test/listener_startup_gate_test.exs, apps/alchemy_core/test/protocol_pipeline_test.exs, apps/alchemy_core/test/telnet_fragmentation_test.exs, apps/alchemy_core/test/frame_size_limit_test.exs, apps/alchemy_core/test/backpressure_test.exs, apps/alchemy_core/test/idle_timeout_test.exs, apps/alchemy_core/test/connection_crash_isolation_test.exs, apps/alchemy_core/test/transport_adapter_swap_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13

Write the tests against the frozen contracts in Global constraints. Reference not-yet-existing modules through aliases so the suite compiles but fails red. Do not touch `lib/` or `mix.exs`. Write the support modules first:

- **`AlchemyCore.TestTransport`** (`test_transport.ex`) is a distinct in-memory implementation of `AlchemyCore.Transport`; it must not wrap the Thousand Island adapter.
  - `connect(connection_opts)` builds a `Handle` whose `pid` is a small client process owned by the test, calls `AlchemyCore.Connection.start/2`, and returns a client.
  - `write(client, bytes)` delivers `{:data, bytes}` and waits for the ack.
  - `recv(client, timeout)`, `close(client)`, and `await_closed(client, timeout)` cover reading, client close, and observed server close.
  - `stall(client)` withholds `:sent` replies to simulate a non-reading client.
  - `child_spec/1` and `listener_port/1` are trivial.
- **Fixtures** (`protocol_fixtures.ex`):
  - `AlchemyCore.TestProtocol.Line` implements `Alchemy.Protocol.Handler`. It owns option 230 and accepts `DO 230` by replying `WILL 230`. It sends `{:negotiated, event}` to the `:notify` pid from its opts. It turns lines into `{:test_line, bin}` frames and raises on the line `"crash!"`. It encodes `{:echo, {:test_line, bin}}` as `"<<" <> bin <> ">>\r\n"`.
  - `AlchemyCore.TestSession` forwards `{:session_started, conn}` and `{:session_frame, conn, frame}` to its `:notify` pid.
  - `AlchemyCore.TestEchoSession` returns `{:echo, frame}` for every frame, so a peer test can observe the round trip over the socket alone.
- **Pipeline cases** (`pipeline_cases.ex`): `AlchemyCore.TestPipeline` exposes one driver API (`open/2`, `send_bytes/2`, `recv/2`, `await_closed/2`, `conn_pid/1`) over two drivers.
  - `:tcp` starts a listener under `start_supervised` on port 0, with resolved handlers and short limits, and talks to it with `:gen_tcp` (`nodelay: true`).
  - `:test_transport` drives `TestTransport` directly.
  - It also defines one shared case function per S3–S8 assertion, parameterized by driver.
  - The S3–S8 files call those functions with `:tcp`, and S13 calls the same functions with `:test_transport`. That makes "pass unchanged" literal.
- **`fixture_plugins.ex`**: add a `:protocol` fixture manifest that registers `%Registration{type: :protocol_handlers, key: :test_line, module: AlchemyCore.TestProtocol.Line, metadata: []}`.
- **`plugin_startup.ex`**: add an optional env-override argument (keyword of `{app, key, value}`) applied in the peer before `ensure_all_started`, plus a peer-side helper that returns `AlchemyCore.TcpListener.port()`. Existing T2 call sites must keep working unchanged.

Assert each scenario precisely:

| Scenario | Assertions |
|---|---|
| S1 | Wait for `{:session_started, pid}` and check that `pid` appears in `DynamicSupervisor.which_children(AlchemyCore.ConnectionSupervisor)`. Monitor it and close the client. Assert `{:DOWN, _, _, ^pid, :normal}`, and use `capture_log` to show no error report. |
| S2 | Boot a peer with the failing `:missing` fixture and override the peer's listener `port` with `Application.fetch_env!(:alchemy_core, :mud_port)`. First assert that this value equals `String.to_integer(System.fetch_env!("MUD_PORT"))`. Assert `{:failed_to_start_child, AlchemyCore.PluginSupervisor, _}`, that the peer has no registered `TcpListener`, and that `:gen_tcp.connect(~c"127.0.0.1", mud_port, [], 500)` returns `{:error, _}`. Before booting, assert that the port is free by binding it and releasing it, so a stray server produces a clear failure instead of a false pass. |
| S3 | **In-process (`:tcp`):** assert the exact `{:session_frame, _, {:test_line, "hello"}}` and the exact echo bytes. **Peer:** configure the peer with the `:protocol` fixture, `protocol_handlers: [:test_line]`, `TestEchoSession`, and port 0. Connect from the parent to the port the peer reports, and assert that `"hello\r\n"` comes back as `"<<hello>>\r\n"`. This proves registration through #2 end to end. |
| S4–S6 | Send one byte per `:gen_tcp.send`, with a short `Process.sleep` between sends so the bytes go out as separate TCP segments. Assert the same events, frames, and bytes as the single-write control. S6 also asserts that no `{:negotiated, _}` message arrived. |
| S7/S8 | Set `max_frame_bytes: 1024` and stream 1 MiB in 8 KiB chunks. Sample `:erlang.process_info(conn, [:memory, :binary])` while streaming, and assert total memory stays below 256 KiB and referenced binary bytes stay below 64 KiB. Assert the truncated frame is exactly 1024 bytes and the connection stays open (S7), or that the server closes the socket (S8). |
| S9 | Set `max_output_queue_bytes: 65_536`, transport option `send_timeout: 200`, and a small `sndbuf`. Attach a `:telemetry` handler to `[:alchemy, :connection, :slow_client_disconnect]`, never `recv` on the client, and `push` 16 KiB `{:text, _}` messages until the server closes the socket, with an upper bound. Assert exactly one event, with `queued_bytes > limit_bytes` and the matching `connection` pid. |
| S10 | Run S9 alongside a normal client that keeps round-tripping frames, and assert none of its frames are lost and it is never closed. |
| S11 | Set `idle_timeout_ms: 300`. Assert the socket is still open at 200 ms and closed by 1 500 ms. |
| S12 | Send `"crash!"` on connection A. Assert A's pid exits abnormally and is not restarted, that the `AlchemyCore.ConnectionSupervisor` and test listener pids are unchanged and alive, and that connection B still round-trips. |
| S13 | Run the shared S3–S8 case functions plus the S11 idle case with `:test_transport`. |

Use `async: false` wherever global supervisors or telemetry are involved. Avoid unbounded sleeps. After this task every new file must compile and fail.

### Task 2. Add Thousand Island and freeze the transport, protocol, and session contracts
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/mix.exs, mix.lock, apps/alchemy_core/lib/alchemy_core/transport.ex, apps/alchemy_core/lib/alchemy_core/transport/handle.ex, apps/alchemy_core/lib/alchemy/protocol/handler.ex, apps/alchemy_core/lib/alchemy/protocol/transform.ex, apps/alchemy_core/lib/alchemy/session.ex, apps/alchemy_core/lib/alchemy_core/session/noop.ex
**Covers:** S3, S13

Add `{:thousand_island, "~> 1.4"}` and an explicit `{:telemetry, "~> 1.0"}` to `alchemy_core` deps, run `mix deps.get`, and commit `mix.lock`. Then define, exactly as specified in Global constraints:
- the `AlchemyCore.Transport` behaviour and `Handle` struct, including the documented message shapes;
- the `Alchemy.Protocol.Handler` behaviour, with `output_transform/1` as an `@optional_callbacks`;
- the `Alchemy.Protocol.Transform` behaviour (`transform(iodata, state) :: {iodata, state}`);
- the `Alchemy.Session` behaviour, with `terminate/2` optional;
- `AlchemyCore.Session.Noop`.

Document every callback and the one-handler-per-option rule. Add no runtime behavior. Run `mix compile --warnings-as-errors`. After this task, Task 1's support modules should compile without undefined-behaviour warnings.

### Task 3. Implement the base Telnet parser and encoder
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy_core/telnet/parser.ex, apps/alchemy_core/lib/alchemy_core/telnet/encoder.ex, apps/alchemy_core/test/telnet_parser_test.exs
**Covers:** S4, S5, S6, S7, S8

Implement the pure `AlchemyCore.Telnet.Parser` and `AlchemyCore.Telnet.Encoder` from "Base Telnet parser and limits". Keep them free of process, transport, and plugin dependencies. In `telnet_parser_test.exs`, add unit tests that feed every split point of these inputs one at a time:
- `IAC DO opt`;
- `IAC SB opt ... IAC IAC ... IAC SE`;
- `text CR LF`;
- `text 255 255 text CR LF`;
- `CR NUL`.

Each split must produce events identical to the unsplit feed. Also test both oversize policies on the line buffer and the SB buffer, and that a parser's retained binary stays bounded after it is fed a large chunk (`:binary.referenced_byte_size/1` stays at or below `max_frame_bytes` plus a small constant). The socket-level S4–S8 tests stay red until Task 4.

### Task 4. Build the connection process and dynamic connection supervisor
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2, 3
**Files:** apps/alchemy_core/lib/alchemy_core/connection.ex, apps/alchemy_core/lib/alchemy_core/connection/negotiation.ex, apps/alchemy_core/lib/alchemy_core/connection/output_queue.ex, apps/alchemy_core/lib/alchemy_core/connection_supervisor.ex, apps/alchemy_core/test/connection_negotiation_test.exs
**Covers:** S3, S4, S5, S6, S7, S8, S9, S11, S12, S13

Convert `ConnectionSupervisor` to a `DynamicSupervisor` while keeping its name and child ID. Implement `AlchemyCore.Connection` exactly as specified in "Connection process":
- option validation, the inbound and outbound paths, handler dispatch, and the session callbacks;
- negotiation with RFC 1143-style loop avoidance, per-option timeouts, and the post-negotiation transform gate, all kept in `negotiation.ex`;
- the bounded output queue with one write in flight and the slow-client telemetry, kept in `output_queue.ex`;
- the idle timer;
- the `:normal` / `{:shutdown, _}` exit reasons.

The connection must reference transports only through `handle.adapter`. It must ack each inbound chunk only after it finishes processing that chunk, and it must never block waiting on the transport.

Make S13 (`transport_adapter_swap_test.exs`) green with `TestTransport`. Do not edit Task 1's scenario tests. Negotiation timeouts and the transform gate have no QA scenario. Cover them with unit tests in a new file, `connection_negotiation_test.exs`, which drives `TestTransport` with an inline handler. The tests must show the following:
- an unanswered `WILL` offer delivers `{:timeout, opt}` after `negotiation_timeout_ms`;
- the connection stays open after that timeout;
- a transform that `output_transform/1` returns applies only to bytes queued after the accepting `negotiate/2` call;
- an unowned `DO x` gets `WONT x` exactly once.

Run `mix compile --warnings-as-errors`, the S13 file, and the new file. The socket-driven files stay red until Task 5.

### Task 5. Add the Thousand Island adapter and the gated listener
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 1, 2, 4
**Files:** apps/alchemy_core/lib/alchemy_core/transport/thousand_island.ex, apps/alchemy_core/lib/alchemy_core/transport/thousand_island/handler.ex, apps/alchemy_core/lib/alchemy_core/tcp_listener.ex, config/config.exs, config/runtime.exs, apps/alchemy_runtime/test/release_smoke_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12

Implement `AlchemyCore.Transport.ThousandIsland` and its handler as specified in "Transport adapter boundary":
- `read_timeout: :infinity`;
- the selective-receive ack in `handle_data`;
- handler-owned blocking sends bounded by `send_timeout`;
- `close/1` usable from any process;
- socket close when the connection process goes `:DOWN`;
- `listener_port/1` via `ThousandIsland.listener_info/1`.

Rewrite `AlchemyCore.TcpListener` as described in "Listener and configuration": a registered `Supervisor` with the plugin-gate check, handler-key resolution, the option-overlap check, connection opt validation, and `port/1`. Add the committed `config.exs` block and the `MUD_PORT` handling in `runtime.exs`, which is required in every env and binds `0` in `:test`.

Update `release_smoke_test.exs`:
- pass `MUD_PORT` from the environment;
- keep `listener_alive` and the ten child IDs;
- replace `listener_ports == 0` / `listener_sockets == 0` with a successful `:gen_tcp.connect` to `MUD_PORT` while the release runs.

Confirm the existing T2 peer tests still pass. They copy `port: 0` from the parent env. Run the full suite with `set -a; . ./.env.worktree; set +a; mix test`, then `mix compile --warnings-as-errors` and `mix format`. All of S1–S13 and every T29/T2 test must pass.

### Task 6. Document the socket server
**Role:** tech-writer
**Tier:** pool
**Wave:** 5
**Depends on:** 2, 3, 4, 5
**Files:** README.md
**Covers:** S2, S3, S9

Update `README.md`:
- remove the "listener is a placeholder" wording;
- document `MUD_PORT`: required, no default, bound to `0` under `mix test`;
- document the startup gate: no port opens if plugin registration fails;
- describe the transport adapter boundary, and how to swap adapters by setting `transport`;
- add a short `Alchemy.Protocol.Handler` example registered as `:protocol_handlers`, and configured through `connection: [protocol_handlers: [...]]`;
- describe the `Alchemy.Session` behaviour (implemented by #17);
- describe every connection limit and the oversize policies;
- document the telemetry event `[:alchemy, :connection, :slow_client_disconnect]` with its measurements and metadata.

Do not touch code or tests.
