# Plan: Protocol plugin: GMCP
**Status:** Approved
**Task:** T7 Protocol plugin: GMCP (#7)
**PRD:** GitHub issue #7@b38bb36

## Global constraints

Source of truth: `qa-plan.md`, Approved at `d60e883`. AC1–AC9 and S1–S9 are approved there, including the AC7/S7 amendment: outbound JSON is valid UTF-8, unencodable data returns `{:error, :invalid}`, and IAC doubling is proven on the `encode/2` path. Every scenario is automated, and none is user-facing. There is no PRD body beyond the issue title, and no architecture or UX document. No seed data, sign-off accounts, flags or `.maestro/signoff/*.local.json` are needed. Postgres is used only because booting `:alchemy_core` starts `Alchemy.Repo`.

**Scope.** Add one umbrella app, `apps/alchemy_gmcp`. It is a T2 plugin that registers one `:protocol_handlers` handler owning Telnet option 201 (GMCP). The handler offers `WILL 201`, accepts the client's `DO 201`, and decodes `IAC SB 201` bodies into one session frame. It keeps the client's `Core.Supports` set and exposes a server-to-client send API. Negotiation state goes through `AlchemyTelnet.QMethod`. JSON goes through Elixir's built-in `JSON` module. Bytes go out through `AlchemyCore.Connection.push/2` or a session `handle_frame/2` return, then this handler's `encode/2`.

**Core change: none.** Do not modify `apps/alchemy_core/**`, `apps/alchemy_telnet/**`, `config/**`, the root `mix.exs`, or the releases. Sibling plugins (T9 MTTS, T10 NAWS, T11 CHARSET, T12 ECHO, T16 EOR) each add their own `apps/alchemy_<name>` app in parallel. A core edit here would collide with all of them. Nothing in AC1–AC9 needs a new core callback: `decode/2` already delivers subnegotiation, `encode/2` already turns a pushed term into queued bytes, and `Encoder.command(:subnegotiation, {option, payload})` already doubles `0xFF`.

Out of scope:
- enabling `:alchemy_gmcp` in `config :alchemy_runtime, :plugins` or in the `alchemy` release;
- what a game session does with a GMCP frame after it arrives;
- `Core.Goodbye`, `Core.Ping` replies, and any package other than recognizing `Core.Hello` and applying `Core.Supports.Set`, `.Add`, and `.Remove`;
- a connection-state query API for handler data. `Connection.info/1` stays as it is.

### Verified project facts

Checked on this worktree at `5c7b969` (Elixir 1.20.5, apps declare `elixir: "~> 1.20"`). These describe the current code; they are not proposals.

- **Handler callbacks.** `Alchemy.Protocol.Handler` has `options/0`, `init/1`, `negotiate/2`, `decode/2`, `encode/2`, and optional `output_transform/1`. Only `init/1` and `negotiate/2` return `negotiation_out()` (`{:will | :wont | :do | :dont, byte}` or `{:subnegotiation, byte, iodata}`). `decode/2` returns only `{:frames, frames, state} | {:pass, state}` and cannot send bytes.
- **Outbound path.** `AlchemyCore.Connection.push/2` is `GenServer.call(conn, {:push, message})`. The connection runs `encode/2` on each handler and queues the first `{:ok, iodata, state}`. `{:text, text}` with no handler claiming it is `Encoder.escape/1`. Any other unclaimed term is logged and dropped. `OutputQueue.push/2` skips a write of length 0. `push/2` from inside the connection process deadlocks; a session `handle_frame/2` must return the outbound term instead of calling `push/2`.
- **Negotiation.** `Negotiation` owns option state. A positive verb on `:yes` never calls the handler. A negative verb on `:no` never calls the handler. A positive verb on `:no` sets `:requested`, calls the handler, and sends `WONT`/`DONT` if the handler leaves the side `:requested`. `emit_one/2` drops a positive verb when the side is already `:yes` or `:wantyes`, and drops a negative verb when the side is already `:no`. Init output `{:will, 201}` sets local to `:wantyes` and arms the negotiation timer.
- **Parser.** `IAC IAC` inside SB becomes one `0xFF` byte before `decode/2`. A split between those two `IAC` bytes is reassembled. SB bodies are capped at `max_frame_bytes`.
- **`AlchemyTelnet.QMethod`** is pure and option-agnostic (`new/0`, `state/3`, `request/4`, `inbound/3`, `timeout/3`). Depending on `{:alchemy_telnet, in_umbrella: true}` puts it on the code path. `PluginLoader.load/1` does not call `ensure_all_started` and does not read `.app` `:applications`. `alchemy_telnet` has no `mod:`. The dependency does not register `:telnet_baseline` and must not be `runtime: false`.
- **JSON.** `JSON` is in the Elixir standard library. `JSON.encode/1` does not exist. `JSON.encode!/1` encodes a term with the standard encoder. `JSON.decode/1` returns `{:ok, term} | {:error, reason}`. Object keys are strings. `null` decodes to `nil`. `JSON.encode!(<<255>>)` raises `ErlangError` `{:invalid_byte, 255}` because strings must be UTF-8. `JSON.decode/1` of a byte 255 returns `{:error, {:invalid_byte, offset, 255}}`. Leading whitespace is accepted. `mix.lock` has no Jason entry. No Jason dependency is added.
- **Session callbacks.** `Alchemy.Session` requires `init/2` and `handle_frame/2`. `init(context, opts)` receives `%{connection: pid(), peer: term(), options: map()}` and returns `{:ok, state, [message]}` or `{:stop, reason, [message]}`. `handle_frame(frame, state)` returns `{:ok, state, [message]}` or `{:stop, reason, state, [message]}`. `terminate/2` is optional. `AlchemyCore.TestSession.init/2` is the reference shape.
- **Plugin wiring.** `config :alchemy_runtime, :plugins, []` is committed. `apps/alchemy_runtime/test/plugin_list_test.exs` asserts it. `AlchemyCore.DependencyGraphTest` does not forbid `:alchemy_gmcp`, so S1 checks the core closure from the plugin side, as T6 did. `TcpListener` puts resolved `protocol_handlers` before `connection: [handlers: …]`.
- **Tests.** `AlchemyCore.TestPipeline`, `TestSession`, and `TestTransport` are compiled for `MIX_ENV=test` and are already used from `apps/alchemy_telnet`. In `:test`, `config/runtime.exs` binds the listener to port 0 and sets `:alchemy_core, :mud_port` from `MUD_PORT`. `AlchemyTelnet.TestPeer` hard-codes `:plugins` to `[:alchemy_telnet]`. `AlchemyTelnet.TestSibling` owns option 201, so this app cannot reuse it.
- **README.** `## Telnet socket server` → `### Baseline Telnet options`, then `## Plugins`.

### Assumptions to verify (Task 1)

- **A1.** `{:alchemy_telnet, in_umbrella: true}` compiles next to `{:alchemy_core, in_umbrella: true}`, and `alchemy_telnet`'s `test/support` modules do not clash with this app's. Every new module uses the `AlchemyGmcp.` prefix. Prove it with `MIX_ENV=test mix compile --warnings-as-errors`.
- **A2.** Umbrella `mix test` runs one app at a time, so S9 never binds `MUD_PORT` together with T3's S2 or T6's S8. S9 still prechecks that the port is free.

### Decision: JSON is Elixir's `JSON` module, valid UTF-8 only

`AlchemyGmcp.Outbound` calls `JSON.encode!/1` and `JSON.decode/1`. There is no Jason dependency, no `Jason` alias, and no custom encoder passed to `JSON.encode!/2`. Atom keys are encoded with `Atom.to_string/1` (`%{hp: 1}` and `%{"hp" => 1}` both become `{"hp":1}`). The JSON text is valid UTF-8.

A term `JSON.encode!/1` cannot encode becomes `{:error, :invalid}` and queues nothing. That includes a non-UTF-8 binary (`<<255>>`, `<<0xC3, 0x28>>`), a pid, a tuple, and a function. Rescue `ErlangError`, `Protocol.UndefinedError`, and `JSON.EncodeError`.

Telnet IAC escaping is separate from JSON. `encode/2` passes the finished SB body through `Encoder.command(:subnegotiation, {201, body})`, which doubles every `0xFF`. S7 proves that doubling by pushing an already-built body, `{:alchemy_gmcp, :send, <<"Char.Note ", 255, "x">>}`, not by putting byte 255 inside a JSON term.

Inbound `JSON.decode/1` of a raw `0xFF` still fails. That body is claimed and produces no session frame (AC6). AC5's literal `0xFF` is carried in the message name, which is outside the JSON text.

Rejected: adding Jason. It is not a direct dependency, and Elixir 1.20 already ships `JSON`.

Rejected: a custom `JSON.encode!/2` encoder that writes a raw `0xFF` inside a JSON string. Outbound JSON stays valid UTF-8. IAC doubling belongs to `encode/2`.

### Decision: the session frame, including no JSON

`decode/2` emits exactly one frame for a deliverable `SB 201` body:

```elixir
{:gmcp, %{
  message: binary(),
  data: :absent | {:json, term()},
  supports: %{optional(String.t()) => nil | non_neg_integer()},
  supported: boolean(),
  core: nil | :hello | :set | :add | :remove
}}
```

- `message` is the raw bytes before the first `0x20`, original case preserved.
- `data` is `:absent` when that space is missing. `JSON.decode!("null")` is `nil`, so `:absent` is the no-JSON value and `{:json, nil}` is JSON `null`.
- `{:json, term}` is the `JSON.decode/1` result. Object keys are strings. Arrays stay lists.
- `supports` is the map **after** this message's Supports update.
- `supported` is membership of this message against that map.
- `core` is the case-insensitive Core kind, or `nil`.

The first `0x20` splits the body. The remainder, including further spaces, is the JSON text. No `0x20` means `:absent`. A tab is not a separator.

**Inbound name (what may be delivered).** The name is non-empty, contains at least one `.`, does not start or end with `.`, and has no empty segment (`..`). Segments may hold any byte except `.` and `0x20`, including `0xFF`. This is how S5's literal byte reaches the session: message `<<"Core.He", 255, "llo">>`, `data: :absent`.

**Outbound name (what `send/3` accepts).** One or more extra segments, ASCII only:

```
segment = [A-Za-z][A-Za-z0-9_]*
message = segment ("." segment)+
```

`Core.Hello` and `Core.Supports.Set` match. `Core`, `Core.`, `.Hello`, `Core.Hello extra`, and any name containing `0xFF` or a space do not.

**Claimed `SB 201` that produces no session frame.** `decode/2` returns `{:frames, [], state}` for every option-201 subnegotiation that is not delivered: empty body, a name that fails the inbound rule, JSON for which `JSON.decode/1` returns `{:error, _}`, and any `SB 201` while `QMethod.state(q, :us, 201)` is not `{:yes, _}`. Supports stay unchanged. The empty frame list stops the handler chain, so a later handler never sees that `SB 201`. The body is not buffered. Invalid JSON is not turned into `{:json, _}` or into a raw-JSON frame.

Lines, commands, and every other option's subnegotiation return `{:pass, state}`.

Rejected: `data: nil` for "no JSON". It is indistinguishable from JSON `null`.

Rejected: `{:pass, state}` for a rejected `SB 201`. The next handler would then decode option 201.

Rejected: emitting a frame for invalid JSON with the raw text attached. AC6 forbids a fabricated message, and S6 asserts no frame.

### Decision: `Core.Supports` state

The handler stores

```elixir
%{"char" => 1, "char.skills" => 1, "room" => nil}
```

Keys are `String.downcase/1` of the package. The value is a non-negative integer, or `nil` when the client omitted the version. The initial map is `%{}`.

An entry is a JSON string:

- `"Char"` → `{"char", nil}` when the package matches `segment ("." segment)*`;
- `"Char 1"` → `{"char", 1}`. The version is one space and `^[0-9]+$`, parsed with `String.to_integer/1` (`"01"` is `1`, `"0"` is `0`);
- anything else (`"Char 1 extra"`, `"Char  1"`, `" Char"`, `"Char -1"`, `""`, a non-string) is an invalid entry.

`core` is decided by downcasing `message` and comparing it to `core.hello`, `core.supports.set`, `core.supports.add`, and `core.supports.remove`.

| Kind | Payload | Result |
|---|---|---|
| `:hello` | any, including a JSON array | supports unchanged |
| `:set` / `:add` / `:remove` | `{:json, list}` of valid entries, or `[]`, and the stored map would have at most 256 keys | applied |
| `:set` / `:add` | valid entries whose stored map would have more than 256 keys | supports unchanged; the frame is still emitted |
| `:set` / `:add` / `:remove` | `:absent`, `{:json, nil}`, a non-list, or a list with any invalid entry | supports unchanged; the frame is still emitted |
| other | any | supports unchanged |

Apply rules, all-or-nothing:

- **Set** replaces the map. Duplicate packages: the later entry wins (`["Char 1", "char 2"]` → `%{"char" => 2}`). `[]` replaces with `%{}`.
- **Add** puts each entry into the current map, overwriting that package's version.
- **Remove** deletes by downcased package. The version in the entry is not compared. A missing package is a no-op. `["ROOM 9"]` removes `"room"`.
- **Cap.** `@max_supports` is `256`, exposed as `AlchemyGmcp.Message.max_supports/0`. Count keys in the map that would be stored, after duplicate packages collapse. If that size is greater than 256, Set or Add leaves the current map unchanged and still emits the frame. A Set of 256 keys is stored. An Add that only overwrites existing keys stays within the cap and is stored. Remove is not rejected for size.

Leaving `:yes` on `:us` (a `DONT`, including the peer turning GMCP off) sets supports back to `%{}`. A later `DO` starts from an empty map. Data received while not `:yes` does not update the map.

**Membership.** Downcase the message and take every leading dot-prefix (`Char.Skills.List` → `"char"`, `"char.skills"`, `"char.skills.list"`). `supported` is true when any prefix is a key. `"Char 1"` therefore covers `Char.Vitals` and does not cover `Room.Info`. `"Char.Skills 1"` covers `Char.Skills.List` and does not cover `Char.Vitals`.

Rejected: a `MapSet` of the original `"Char 1"` strings. It cannot replace a version, and `"Char 1"` and `"char 1"` would both remain.

Rejected: applying the valid entries of a mixed list. One bad entry must not half-update the set.

Rejected: a new core API to read handler state. `Connection.info/1` does not return it, and adding that callback would edit `alchemy_core`. The frame's `supports` and `supported` fields are the session-facing view. With `:notify` set, the handler also sends `{:alchemy_gmcp, :decoded, frame_map}` after a delivered frame.

### Decision: offer `WILL 201` on the local side only

GMCP is one direction of negotiation. The server `WILL`s option 201; the client `DO`s it. Payloads then flow both ways inside `SB 201`. The handler does not enable the remote side.

`init/1` always runs `QMethod.request(QMethod.new(), :us, 201, :enable)` and returns that `{:will, 201}`. There is no opt to skip the offer.

`negotiate/2` for option 201 calls `QMethod` and returns its outs:

| Event | Call | What the wire does |
|---|---|---|
| `{:do, 201}` | `inbound(q, event, true)` | From `:wantyes`: no further bytes, local becomes `:yes` (normal answer and crossed offer). From `:no` (after the offer timer): `{:will, 201}` and local `:yes`. Core never delivers `DO` when local is already `:yes`. |
| `{:dont, 201}` | `inbound(q, event, true)` | From `:wantyes`: no further bytes, local `:no`. From `:yes`: Q-method returns `{:wont, 201}`, which core drops because it has already queued `WONT` and set `:no`. Supports reset to `%{}`. |
| `{:will, 201}` | `inbound(q, event, false)` | `{:dont, 201}`. Remote stays `:no`. Each new `WILL` draws its own `DONT`, because this side is never settled `:yes`. |
| `{:wont, 201}` | `inbound(q, event, false)` | `[]` while remote is `:no`. |
| `{:timeout, 201}` | `timeout(q, :us, 201)` | Local `:no`, no bytes. Do not call `timeout/3` on `:him`. |
| any other option | state unchanged, `[]` | Core does not call the owner for an option it does not own. The clause is defensive. |

When `:notify` is a pid, every `negotiate/2` call sends `{:alchemy_gmcp, :negotiated, event, QMethod.state(q, side, 201)}`. `side` is `:us` for `do`, `dont`, and `timeout`, and `:him` for `will` and `wont`.

`QMethod` is the only option-201 negotiation state. After each call, `:us` is `{:no, :empty}`, `{:wantyes, :empty}`, or `{:yes, :empty}`, and `:him` is `{:no, :empty}`. The handler never calls `request/4` with `:disable`, so it never has to finish a `:wantno`.

Rejected: also answering `WILL 201` with `DO 201`. That enables a side GMCP does not use, and a settled remote `:yes` would swallow later `WILL`s.

Rejected: a private `:wantyes`/`:yes` table. AC2 requires `AlchemyTelnet.QMethod`.

### Decision: `AlchemyGmcp.send/3` queues through the connection

```elixir
@spec outbound(message :: binary(), data :: :absent | term()) ::
        {:ok, {:alchemy_gmcp, :send, binary()}} | {:error, :invalid}
def outbound(message, data \\ :absent)

@spec send(GenServer.server(), message :: binary(), data :: :absent | term()) ::
        :ok | {:error, :invalid | :slow_client | :closed}
def send(conn, message, data \\ :absent)
```

The default makes `outbound/1` and `send/2` the same functions as `outbound/2` and `send/3`. Absent data is always the one-argument call: `outbound("Core.Ping")`, `send(conn, "Core.Ping")`, and `apply(AlchemyGmcp, :outbound, ["Core.Ping"])`. A payload uses the longer arity: `send(conn, "Char.Vitals", %{"hp" => 1})`. `build/2` takes the same default (`build(message, data \\ :absent)`).

`outbound/2` checks the strict message grammar, then builds the SB payload: the message alone when `data` is `:absent`, otherwise `message <> " " <> json` from `JSON.encode!/1`. `nil` is JSON `null`, not "no JSON". `send/3` pushes that term with `AlchemyCore.Connection.push/2`.

`encode/2` matches `{:alchemy_gmcp, :send, body}` when `body` is a binary. If `:us` is `{:yes, _}`, it returns `{:ok, Encoder.command(:subnegotiation, {201, body}), state}`. Otherwise it returns `{:ok, [], state}`, the queue skips the empty write, and `push/2` still returns `:ok`. Every other term returns `:pass`, including `{:text, _}`.

A session that is running inside the connection returns the term from `outbound/1` (or `outbound/2` when there is a payload) in the message list of `handle_frame/2`. It does not call `send/3` there. Callers outside the connection, including a test or a session process that is not the connection, use `send/2` or `send/3`.

Rejected: `:gen_tcp.send` or `AlchemyCore.Transport.Handle` from this app. AC7 forbids touching the socket.

Rejected: returning `{:subnegotiation, 201, body}` from `decode/2`. That callback cannot return wire output.

Rejected: teaching `decode/2` to return bytes. That is a core change.

### Decision: the S9 peer reads `MUD_PORT` and does not change default config

S9 uses `AlchemyGmcp.TestPeer.with_live_peer/3` in `apps/alchemy_gmcp/test/support/test_peer.ex`, a copy of `AlchemyTelnet.TestPeer.with_live_peer/2` with the plugin list as an argument. It starts a `:peer` on the parent's code paths, copies the env of `:alchemy_core`, `:alchemy_runtime`, `:logger`, `:ecto`, `:ecto_sql`, `:postgrex`, and `:db_connection`, deep-merges overrides, sets `:alchemy_runtime, :plugins` last, runs `ensure_all_started(:alchemy_core)`, and always stops the peer.

The test passes `[:alchemy_gmcp]` and:

```elixir
[{:alchemy_core, AlchemyCore.TcpListener,
  [port: mud_port, connection: [protocol_handlers: [:gmcp], session: AlchemyGmcp.LiveEcho]]}]
```

`mud_port` is `Application.fetch_env!(:alchemy_core, :mud_port)`. The test asserts it equals `String.to_integer(System.fetch_env!("MUD_PORT"))`. No port number is written in the test or in this plan. `AlchemyGmcp.LiveEcho` lives in `test/support` and is not part of the plugin.

Rejected: reusing `AlchemyTelnet.TestPeer`. It hard-codes `[:alchemy_telnet]`.

Rejected: putting `:alchemy_gmcp` in `config/config.exs`. It would fail `plugin_list_test.exs` and turn the plugin on by default.

### Package and interfaces

**App.** `apps/alchemy_gmcp/mix.exs` copies `apps/alchemy_telnet/mix.exs` with `app: :alchemy_gmcp`, `env: [plugin_manifest: AlchemyGmcp.Manifest]`, and deps `[{:alchemy_core, in_umbrella: true}, {:alchemy_telnet, in_umbrella: true}]`. `elixirc_paths(:test)` is `["lib", "test/support"]`. No `mod:`. `test/test_helper.exs` matches `alchemy_telnet`: `Alchemy.TestSupport.setup_database!([])` through `apply/3`, then `ExUnit.start()`. No migrations.

**Manifest.** `AlchemyGmcp.Manifest`, `@behaviour Alchemy.Plugin`:

```elixir
%Alchemy.Plugin.Manifest{
  id: :gmcp,
  version: "0.1.0",
  contract_version: Alchemy.Plugin.contract_version(),
  registrations: [
    %Alchemy.Plugin.Registration{
      type: :protocol_handlers,
      key: :gmcp,
      owner: :gmcp,
      module: AlchemyGmcp.Handler,
      contract_version: Alchemy.Plugin.contract_version(),
      metadata: []
    }
  ]
}
```

`requires` stays `[]`. `QMethod` is a library call, not a plugin requirement.

**Message.** `AlchemyGmcp.Message` is pure. It exposes the inbound split, the inbound name rule, the strict outbound name rule, `core` classification, Supports apply (including `max_supports/0`), and prefix membership. It does not start a process or touch a socket. `String.downcase/1` on a binary that contains `0xFF` leaves that byte in place (verified); use it for keys and Core comparison.

**Outbound.** `AlchemyGmcp.Outbound.build/2` (`build(message, data \\ :absent)`) implements the JSON decision with `JSON.encode!/1` and returns `{:ok, body} | {:error, :invalid}`. `AlchemyGmcp.outbound/2` and `AlchemyGmcp.send/3` live in `lib/alchemy_gmcp.ex`, use the same default, and call `build/2`.

**Handler.** `AlchemyGmcp.Handler`, `@behaviour Alchemy.Protocol.Handler`:

- `options/0` returns `[201]`.
- `init/1` reads `:notify` (a pid or `nil`, default `nil`) and returns `{:ok, %{q: q, supports: %{}, notify: notify}, outs}` from the offer decision.
- `negotiate/2`, `decode/2`, and `encode/2` follow the decisions above.
- `output_transform/1` is not defined.
- `decode/2` never raises on a binary. A delivered frame is built only from `Message` and the current supports map. Every `{:subnegotiation, 201, _}` returns `{:frames, frames, state}` (`frames` empty when the body is not delivered).

### Invariants

- No file under `apps/alchemy_core/**`, `apps/alchemy_telnet/**`, `config/**`, or the root `mix.exs` changes. `mix.lock` does not change. No hex dependency is added.
- `alchemy_core`'s compiled `.app` closure never reaches `:alchemy_gmcp`.
- The handler answers option 201 only. It claims every `SB 201`, including rejected, malformed, and not-yet-enabled bodies, with `{:frames, [], state}` when there is no session frame. For every other subnegotiation, line, and command it returns `{:pass, state}`.
- A GMCP session frame is emitted only while `:us` is `{:yes, _}`, and only for a body that passes the inbound rules. The Supports map never grows past 256 keys.
- Outbound GMCP bytes are produced only by `encode/2` of `{:alchemy_gmcp, :send, body}`, and only while `:us` is `{:yes, _}`.
- `AlchemyTelnet.QMethod` is the only option-201 negotiation state.
- No hard-coded port. S9 reads `MUD_PORT`. Every other socket binds 0.
- Existing T29, T2, T3, T6, and later suite tests stay green.

### Commands and setup

From the umbrella root:

1. `bin/setup`.
2. `set -a; . ./.env.worktree; set +a; mix test`.
3. `MIX_ENV=test mix compile --warnings-as-errors`.
4. `mix format --check-formatted`.

## Waves

The plan runs in four waves:

1. Task 1 scaffolds `apps/alchemy_gmcp` and writes every failing scenario test, S1–S9.
2. Task 2 implements the pure message and JSON modules.
3. Task 3 implements the manifest, the handler, and `AlchemyGmcp.send/3`.
4. Task 4 adds the README "GMCP" subsection.

No two tasks share a wave. Task 3 calls both pure modules, so it cannot share a wave with Task 2.

### Task 1. Scaffold `apps/alchemy_gmcp` and write failing tests for S1–S9
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_gmcp/mix.exs, apps/alchemy_gmcp/.formatter.exs, apps/alchemy_gmcp/test/test_helper.exs, apps/alchemy_gmcp/test/support/test_peer.ex, apps/alchemy_gmcp/test/support/fixtures.ex, apps/alchemy_gmcp/test/support/gmcp_wire.ex, apps/alchemy_gmcp/test/support/live_echo.ex, apps/alchemy_gmcp/test/gmcp_registration_test.exs, apps/alchemy_gmcp/test/gmcp_negotiation_test.exs, apps/alchemy_gmcp/test/gmcp_decode_test.exs, apps/alchemy_gmcp/test/gmcp_core_packages_test.exs, apps/alchemy_gmcp/test/gmcp_malformed_test.exs, apps/alchemy_gmcp/test/gmcp_send_test.exs, apps/alchemy_gmcp/test/gmcp_coexistence_test.exs, apps/alchemy_gmcp/test/gmcp_live_boot_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9

Create the app skeleton from "Package and interfaces": `mix.exs`, `.formatter.exs`, and `test_helper.exs`. Add no `lib/` modules. Tests reach `AlchemyGmcp`, `AlchemyGmcp.Manifest`, `AlchemyGmcp.Handler`, `AlchemyGmcp.Message`, and `AlchemyGmcp.Outbound` only through `Module.concat/1` and `apply/3`, so `MIX_ENV=test mix compile --warnings-as-errors` passes while every new test fails at runtime. This proves A1.

Support modules:

- `AlchemyGmcp.Wire` builds bytes: `will201/0` is `<<255, 251, 201>>`, `do201/0` is `<<255, 253, 201>>`, `dont201/0` is `<<255, 254, 201>>`, `wont201/0` is `<<255, 252, 201>>`, and `sb(body)` is `IAC SB 201`, `body` with `0xFF` doubled, `IAC SE`.
- `AlchemyGmcp.TestSibling` owns option **202** (not 201, and not 0, 3, or 6). It accepts `DO 202` with `WILL 202`. `negotiate/2` sends `{:sibling, :negotiated, event}` to `opts[:notify]`. `decode/2` sends `{:sibling, :decoded, event}` for every event it is called with, returns `{:frames, [{:sibling_sb, bin}], state}` for `{:subnegotiation, 202, bin}`, and `{:pass, state}` otherwise.
- `AlchemyGmcp.TestPeer.with_live_peer/3` is the S9 peer.
- `AlchemyGmcp.LiveEcho` implements `Alchemy.Session` with the real callbacks. `init(%{connection: conn}, _opts)` registers `conn` as `AlchemyGmcp.LiveEcho` and returns `{:ok, conn, []}`. `handle_frame({:gmcp, %{message: "Core.Hello"}}, state)` binds `{:ok, term} = apply(AlchemyGmcp, :outbound, ["Core.Ping"])` (`outbound/1`, data defaults to `:absent`) and returns `{:ok, state, [{:text, "GMCP Core.Hello\n"}, term]}`. The message is `term`, not the `{:ok, term}` tuple. Every other frame returns `{:ok, state, []}`. `terminate/2` is not defined.

Use `AlchemyCore.TestPipeline` `:test_transport` unless a scenario says otherwise, with `session: {AlchemyCore.TestSession, notify: self()}`. Handler opts include `notify: self()` unless noted. Every connection test receives the init `IAC WILL 201` before other assertions.

| Id | Assertions |
|---|---|
| S1 | `manifest/0` has `id: :gmcp`, `version: "0.1.0"`, `contract_version == Alchemy.Plugin.contract_version()`, and `requires == []`. `PluginLoader.load([:alchemy_gmcp])` returns one `:protocol_handlers` registration: `key: :gmcp`, `owner: :gmcp`, `module` the handler, `options() == [201]`. `snapshot.ids == [:gmcp]`. Walk `alchemy_core.app`'s transitive `:applications` closure the way T6's S1 does and assert `:alchemy_gmcp` is absent. |
| S2 | Handlers `[AlchemyGmcp.Handler]`. No `Process.sleep`. A notify is `assert_receive` (1 000 ms). "No further notify" is `refute_receive` within 200 ms. "No further bytes" is a `TestPipeline.recv` that times out within 200 ms. (a) The first bytes are exactly `will201()`, then no further bytes and no negotiate notify, and `Connection.info(conn).options[201].local == :wantyes`. (b) `do201()` → no further bytes, `assert_receive` `{:do, 201}` with `{:yes, :empty}`. A second `do201()` has no further bytes and no notify. (c) Fresh connection: `dont201()` → no further bytes, `assert_receive` `{:dont, 201}` with `{:no, :empty}`. A second `dont201()` has no further bytes and no notify. (d) Crossed: one chunk `do201() <> do201()` before reading. Total output is exactly one `will201()`, then no further bytes. One notify, state `{:yes, :empty}`, and `refute_receive` of a second notify. (e) After (b), `dont201()` → exactly one `wont201()`. (f) `<<255, 251, 201>>` (`WILL`) → exactly one `dont201()`, and a second `WILL` → a second `dont201()`. (g) `<<255, 253, 99>>` → exactly `<<255, 252, 99>>` and `refute_receive` of a GMCP notify. (h) `negotiation_timeout_ms: 100`. After the init `WILL`, `assert_receive {:alchemy_gmcp, :negotiated, {:timeout, 201}, {:no, :empty}}, 1_000`, then assert local `:no`. Do not sleep. Then `do201()` → exactly one `will201()`, `assert_receive` `{:do, 201}` with `{:yes, :empty}`, and local `:yes`. (i) The handler beam imports `{AlchemyTelnet.QMethod, :request, 4}` and `{AlchemyTelnet.QMethod, :inbound, 3}`. |
| S3 | After `do201()`, `sb("Core.Hello {\"client\":\"Mudlet\"}")` yields `message: "Core.Hello"`, `data: {:json, %{"client" => "Mudlet"}}`, `supports: %{}`, `supported: false`, `core: :hello`. `sb("Core.Ping")` yields `data: :absent`, `core: nil`. `sb("Core.Ping null")` yields `data: {:json, nil}`. `sb("Core.Ping  {\"a\":1}")` (two spaces) yields `data: {:json, %{"a" => 1}}`. The same `sb("Core.Hello {\"client\":\"Mudlet\"}")` sent **before** `do201()` yields no frame; after `do201()` it yields the frame. |
| S4 | One enabled connection. `core.HELLO` with a client object → `core: :hello`, supports still `%{}`. `Core.Supports.Set` with JSON `["Char 1", "Char.Skills 1", "Room 1", "Char 1", "char 2"]` → `%{"char" => 2, "char.skills" => 1, "room" => 1}`, `core: :set`. `cOrE.sUpPoRtS.aDd` with `["comm 1"]` → comm added, `core: :add`. `CORE.SUPPORTS.REMOVE` with `["ROOM 9", "missing 1"]` → `"room"` gone, `"char"` kept, `core: :remove`. `sb("cHaR.Vitals {\"hp\":1}")` → `supported: true`, `core: nil`, supports unchanged. `sb("Room.Info")` → `supported: false`. `sb("Char.Skills.List")` → `supported: true`. `Core.Supports.Set` with `{"nope":true}`, `Core.Supports.Set` with `["Char 1 extra"]`, and `Core.Supports.Add` with `["Char 1", 2]` each emit a frame and leave the map unchanged. `Core.Supports.Set` with `[]` → `%{}`. `Core.Hello` with `["Char 1"]` does not fill the map. `Message.max_supports/0` is `256`. On a fresh enabled connection opened with `max_frame_bytes: 8_192` (`TestPipeline.open(:test_transport, max_frame_bytes: 8_192)`; the default is `1_024` and `:truncate`, and the 256-entry Set body is about 2.2 KB), Set of `"P1"` through `"P256"` (each `"P<n> 1"`) stores 256 keys. Add of `"P1 9"` updates that one version and stays at 256 keys. Add of `"P257 1"` emits a frame and leaves the 256-key map unchanged. Set of `"P1"` through `"P257"` emits a frame and leaves that same map unchanged. Then `dont201()` (one `wont201()` on the wire). A `Core.Supports.Set ["Char 1"]` while disabled yields no frame. `do201()` enables again (one `will201()`) and `sb("Core.Ping")` shows `supports: %{}`. |
| S5 | Enabled. Body `<<"Core.He", 255, "llo">>` written as `sb/1` (the `0xFF` doubled). Split one write between those two `IAC` bytes. The frame `message` is exactly `<<"Core.He", 255, "llo">>`, `data: :absent`, `core: nil`. An unsplit control yields the same frame. Then `"ok\r\n"` yields `{:line, "ok"}` and the connection is alive. |
| S6 | Handlers `[GMCP, TestSibling]`, sibling after GMCP, both `notify: self()`. Enabled. First `Core.Supports.Set` with `["Char 1"]` yields `%{"char" => 1}`. Then, with no GMCP session frame, no crash, and `refute_received {:sibling, :decoded, {:subnegotiation, 201, _}}` after each body: `sb("Core.Hello {")`, `sb("Core")`, `sb("")`, `sb("Core.")`, `sb(".Hello")`, `sb("Core.Hello ")`, and `sb("Core.Supports.Set [")`. Then `sb("Core.Ping")` yields `data: :absent` and supports still `%{"char" => 1}`, and `"look\r\n"` yields `{:line, "look"}`. `Process.alive?(conn)`. |
| S7 | Enabled, from the test process. `send(conn, "Core.Ping")` queues exactly `sb("Core.Ping")`. `send(conn, "Char.Vitals", %{"hp" => 1})` queues exactly `sb("Char.Vitals {\"hp\":1}")`. `send(conn, "Core.Ping", nil)` queues `sb("Core.Ping null")`. `send(conn, "Core", %{})`, `send(conn, "Core.Hello extra")`, `send(conn, "Core.Hello", self())`, `send(conn, "Char.Note", <<255>>)`, and `send(conn, "Char.Note", %{"t" => <<255>>})` each return `{:error, :invalid}` and a short recv shows no new bytes. Before `do201()`, `send(conn, "Core.Ping")` returns `:ok` and the only bytes are the init `WILL`. After `do201()`, `Connection.push(conn, {:alchemy_gmcp, :send, <<"Char.Note ", 255, "x">>})` returns `:ok` and the queued bytes are `<<255, 250, 201, "Char.Note ", 255, 255, "x", 255, 240>>`. A test-local session implements `Alchemy.Session`: `init(_context, _opts)` returns `{:ok, nil, []}`; `handle_frame({:line, "go"}, state)` binds `{:ok, term} = apply(AlchemyGmcp, :outbound, ["Core.Ping"])` and returns `{:ok, state, [term]}` (the message is `term`, not the `{:ok, term}` tuple); any other frame returns `{:ok, state, []}`. Sending `"go\r\n"` queues `sb("Core.Ping")`. That session does not call `push/2`. |
| S8 | Handlers, in order: GMCP (`notify: self()`), `AlchemyTelnet.Handler` (`notify: self()`), `AlchemyGmcp.TestSibling` (`notify: self()`), `{AlchemyCore.TestProtocol.Line, notify: self()}`. Consume init `will201()`. Before `do201()`, `sb("Core.Ping")` yields no GMCP frame and `refute_received {:sibling, :decoded, {:subnegotiation, 201, _}}`. Send `do201()` and assert local 201 `:yes` and no telnet or sibling notify for 201. `IAC DO 0` → `IAC WILL 0` and `{:alchemy_telnet, :negotiated, {:do, 0}, {:yes, :empty}}` only. `IAC DO 3` → `IAC WILL 3`. `IAC DO 6` → `IAC WILL 6 IAC WONT 6`. `IAC DO 202` → `IAC WILL 202` and `{:sibling, :negotiated, {:do, 202}}`. `sb("Core.Ping")` → one GMCP frame and `refute_received {:sibling, :decoded, {:subnegotiation, 201, _}}`. `sb("Core.Hello {")` yields no GMCP frame and the same refute. `IAC SB 202 "a" IAC IAC "b" IAC SE` → `{:sibling_sb, <<"a", 255, "b">>}` and no GMCP frame. Byte-at-a-time versus one-chunk: `IAC DO 0` plus that sibling SB match. `max_frame_bytes: 1_024`, `:truncate`: a 4 KiB SB 202 yields a 1 024-byte sibling payload, and a 4 KiB SB 201 of `"A"` yields no GMCP frame and `refute_received {:sibling, :decoded, {:subnegotiation, 201, _}}`. `"x" <> <<255, 255>> <> "y\r\n"` yields `{:test_line, <<"x", 255, "y">>}`. Three `IAC DO 99` each get `IAC WONT 99`; three `IAC WILL 99` each get `IAC DONT 99`; `IAC DONT 99` and `IAC WONT 99` produce no further bytes (`recv` times out within 200 ms) and `refute_receive` of a GMCP notify in that window. No `{:alchemy_gmcp, :negotiated, {_, opt}, _}` for `opt` in `[0, 3, 6, 99, 202]`. A later `"still\r\n"` still yields `{:test_line, "still"}`. |
| S9 | `async: false`, `@moduletag :live_boot`. Read `mud_port`, assert it equals `System.fetch_env!("MUD_PORT")`, listen and close to precheck it is free, then `with_live_peer/3` as in the S9 decision. Assert `ensure_all_started` returned `{:ok, _}`. From the parent, `:gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)`. Do not call `:gen_tcp.recv(socket, 0, _)`. Read each expected payload with a loop that asks for the remaining byte count (`:gen_tcp.recv(socket, remaining, timeout)`), appends, and stops when the accumulated size equals `byte_size(expected)`. A close before that fails the test. Receive exactly `will201()`, send `do201()`, send `sb("Core.Hello {\"client\":\"live\"}")`. Receive exactly `"GMCP Core.Hello\r\n" <> sb("Core.Ping")`. `:peer.call` `AlchemyGmcp.send(AlchemyGmcp.LiveEcho, "Char.Vitals", %{"hp" => 1})` and receive exactly `sb("Char.Vitals {\"hp\":1}")`. |

Finish with `MIX_ENV=test mix compile --warnings-as-errors` passing and every new test failing for a missing module, not for a typo. Do not edit `mix.lock`.

### Task 2. Implement GMCP message parsing and JSON bodies
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_gmcp/lib/alchemy_gmcp/message.ex, apps/alchemy_gmcp/lib/alchemy_gmcp/outbound.ex
**Covers:** S3, S4, S5, S6, S7

Implement `AlchemyGmcp.Message` and `AlchemyGmcp.Outbound` exactly as in "Package and interfaces" and the frame, Supports, and JSON decisions. `Outbound.build/2` calls `Message` for the strict name check so the two modules share one grammar.

`Message` exposes:

- `split/1` → `{:ok, message, :absent | {:json, term}} | :ignore`;
- `valid_outbound_name?/1`;
- `core/1` → `nil | :hello | :set | :add | :remove`;
- `max_supports/0` → `256`;
- `apply_supports/3` → the next map, unchanged when the kind does not apply, the list is rejected, or the stored map would exceed `max_supports/0`;
- `supported?/2`.

`Outbound.build/2` calls `JSON.encode!/1` only. It does not pass a custom encoder.

Neither module calls `AlchemyCore.Connection` or `Encoder`. Do not edit Task 1 tests. The scenario tests stay red until Task 3 wires these modules into the handler; this task's gate is `MIX_ENV=test mix compile --warnings-as-errors` and `mix format --check-formatted`.

### Task 3. Implement the GMCP handler, manifest, and send API
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 2
**Files:** apps/alchemy_gmcp/lib/alchemy_gmcp.ex, apps/alchemy_gmcp/lib/alchemy_gmcp/handler.ex, apps/alchemy_gmcp/lib/alchemy_gmcp/manifest.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9

Implement `AlchemyGmcp.Manifest`, `AlchemyGmcp.Handler`, and `AlchemyGmcp.outbound/2` plus `AlchemyGmcp.send/3` (both with `data \\ :absent`) per "Package and interfaces" and every decision above. `send/3` is `with {:ok, term} <- outbound(message, data), do: AlchemyCore.Connection.push(conn, term)`. `decode/2` returns `{:frames, _, state}` for every `SB 201`, with an empty frame list when the body is not delivered. The handler's `@moduledoc` documents the frame, the `:absent` versus `{:json, nil}` distinction, the Supports map and its 256-key cap, the `WILL 201` policy, and why `send/3` must not be called from inside `handle_frame/2`.

Change nothing under `apps/alchemy_core`, `apps/alchemy_telnet`, or `config`. Run `set -a; . ./.env.worktree; set +a; mix test`, `MIX_ENV=test mix compile --warnings-as-errors`, and `mix format --check-formatted`. S1–S9 and the existing suite must pass. Do not edit Task 1 tests. A failing exact-byte assertion is a handler or encoder bug, not a reason to loosen the test.

### Task 4. Document the GMCP plugin
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 3
**Files:** README.md
**Covers:** S1, S2, S7, S9

The configured roles are `dev` and `qa`, so this documentation task stays on `dev`.

Add one `### GMCP` subsection to `README.md`, under `## Telnet socket server`, immediately before `## Plugins`. Add only that subsection. Sibling protocol plugins add their own subsections in parallel, so keep the block self-contained. It should cover:

- `apps/alchemy_gmcp`, plugin id `:gmcp`, registration key `:gmcp`, option 201, and that it calls `AlchemyTelnet.QMethod` without listing `:alchemy_telnet` in `:plugins`;
- how to enable it: add `:alchemy_gmcp` to `config :alchemy_runtime, :plugins` and `:gmcp` to `connection: [protocol_handlers: [...]]`. It is off by default;
- the offer: the server sends `IAC WILL 201`, accepts `IAC DO 201`, refuses `IAC WILL 201` with `IAC DONT 201`, and claims `SB 201` without a session frame until the local side is `:yes`;
- the `{:gmcp, %{message, data, supports, supported, core}}` frame, with `:absent` versus `{:json, nil}`, and the Supports map (`"Char 1"` → `%{"char" => 1}`, Set replaces, Add merges, Remove deletes by package, names compared case-insensitively, at most 256 packages);
- `AlchemyGmcp.send(conn, message, data \\ :absent)` and `AlchemyGmcp.outbound(message, data \\ :absent)`, JSON limited to what `JSON.encode!/1` accepts, and that a session returns the outbound term from `handle_frame/2` instead of calling `send/3`;
- that the live listener test reads `MUD_PORT` and that no default port is assigned by this plugin.

Do not touch code or tests.

## Risks

- **Dual negotiation state.** Core and `QMethod` both track option 201. They stay aligned only if the handler returns `QMethod`'s outs and does not keep a second `:yes`/`:no` flag. A future edit that answers `DO` with an extra `WILL` will desynchronize them. S2 locks the wire bytes.
- **`send/3` from `handle_frame/2` deadlocks.** `push/2` is a call into the connection. The README states the `outbound/1` return path.
- **JSON is valid UTF-8 only.** `JSON.encode!/1` rejects a binary containing `0xFF`, and `send/3` then returns `{:error, :invalid}` without queueing. IAC doubling happens later, in `encode/2`, for bytes already in the SB body. Inbound JSON with a raw `0xFF` is claimed and produces no session frame. AC5 covers that byte in the message name.
- **Empty encode while disabled.** `send/3` returns `:ok` when the option is off, and no SB is queued. Callers that need confirmation read the wire or the option state, not the return value alone.
- **Handler order.** GMCP passes lines. A handler listed after it still sees them. GMCP claims every `SB 201`, including rejected bodies, so a sibling never sees option 201 subnegotiation.
- **Supports cap.** A client that advertises more than 256 packages keeps the previous map. The frame still arrives, with `supports` unchanged, so the session can tell the update was refused.
- **README insertion point.** Several protocol plugins insert a subsection immediately before `## Plugins`. The GMCP block is self-contained so the merge is limited to that insertion.
- **Port contention (A2).** S9 binds `MUD_PORT`, as do T3's S2 and T6's S8. The precheck fails loudly if the port is taken.
- **Core test-support coupling.** These tests use `AlchemyCore.TestPipeline` and `TestSession`. Umbrella `mix test` catches a break there.

## Unresolved

- Whether the `alchemy` release should include `:alchemy_gmcp` and enable it by default. That is a product decision. This task leaves the plugin off.
- Whether core should later expose handler state through `Connection.info/1`. Not required for AC1–AC9. The session frame carries `supports`.
