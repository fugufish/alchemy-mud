# Plan: Protocol plugin: CHARSET
**Status:** Draft
**Task:** T11 Protocol plugin: CHARSET (#11)
**PRD:** GitHub issue #11@c924524

## Global constraints

Source of truth: GitHub issue #11 (no acceptance criteria of its own), RFC 2066, and `qa-plan.md` @ `be128b6` (AC1–AC12, S1–S12). Every scenario is automated, and none is user-facing. No UX document, seed data, sign-off accounts, flags, or `.maestro/signoff/*.local.json` are needed.

**Scope.** Add one umbrella app, `apps/alchemy_charset`. It is a T2 plugin that registers one `:protocol_handlers` handler owning only CHARSET, option 42 (RFC 2066). Negotiation goes through `AlchemyTelnet.QMethod`. A finished charset subnegotiation becomes one session frame on the existing pipeline. The plugin does not transcode session text.

Out of scope:

- any edit under `apps/alchemy_core/**`, `apps/alchemy_telnet/**`, or `config/**` (parallel T9 MTTS, T10 NAWS, T12 ECHO, and T16 EOR tasks depend on those trees staying put);
- enabling the plugin in `config/config.exs`, `config/runtime.exs`, or the `alchemy` release;
- editing `apps/alchemy_runtime/test/plugin_list_test.exs` (it already asserts the committed plugin list is `[]`; S11's absence check lives in the charset app);
- a connection-metadata or `Connection.info/1` field for the agreed charset;
- charset translation tables (`TTABLE-IS` is declined, not implemented);
- GMCP, MCCP, ECHO, EOR, MTTS, NAWS, or any option other than 42;
- re-encoding session bytes into the agreed charset.

### Verified project facts

Checked on this worktree at `be128b6`. These describe the current code.

- `Alchemy.Protocol.Handler` callbacks used here: `options/0`, `init/1`, `negotiate/2`, `decode/2`, `encode/2`. `output_transform/1` is optional and this handler does not define it. `init/1` and `negotiate/2` may return `{:subnegotiation, option, iodata}`. `decode/2` may return only `{:frames, frames, state}` or `{:pass, state}`.
- `Connection.decode/2` walks handlers in order and stops at the first `{:frames, frames, state}`, including when `frames` is `[]`. `{:pass, state}` keeps walking. If every handler passes a line, the session receives `{:line, line}`. Any other fully passed event produces no session frame.
- `Connection.handle_frames/2` calls `Alchemy.Session.handle_frame/2` once per frame, in order, inside the connection process. `AlchemyCore.TestSession` forwards that as `{:session_frame, conn, frame}` when started with `notify: self()`, and it returns no output messages.
- `Connection.push/2` is a `GenServer.call`. Calling it from `decode/2` or `negotiate/2` deadlocks, because those callbacks run on the connection. `handle_info/2` ignores messages it does not already understand, so a bare `send(self(), ...)` cannot enqueue bytes.
- `Connection.info/1` returns `queued_bytes`, `options` (`%{opt => %{local: state, remote: state}}`), and handler modules. It has no session frames and no place to put a charset.
- `Negotiation.inbound/3` refuses an unowned positive verb on every repeat, ignores an unowned negative verb, and does not call the handler for a positive verb on a side that is already `:yes` or for a negative verb on a side that is already `:no`. On `:wantyes`, a positive reply becomes `:yes` before the handler is called and a negative reply becomes `:no`. A negative reply while `:yes` makes core queue `WONT` or `DONT` and move that side to `:no` before the handler runs; a matching verb the handler then returns is suppressed. The handler sees `{:timeout, option}` with no side when an offer timer fires. Core has already moved that side to `:no`.
- The output queue writes the first chunk immediately and holds later chunks until the transport reports `:sent`. Two init verbs therefore arrive as two `recv`s.
- `AlchemyCore.Telnet.Parser` turns `IAC IAC` into a single `0xFF` before it emits `{:subnegotiation, option, payload}`. A stray `IAC` inside SB aborts that SB and decodes the following byte as a normal command. `AlchemyCore.Telnet.Encoder.command(:subnegotiation, {option, payload})` quotes `0xFF` in the payload once, on the way out.
- `AlchemyCore.TcpListener` resolves each `:protocol_handlers` key through `PluginRegistry` and calls `init/1` with that registration's `metadata`. `metadata: []` is what `Keyword.get(opts, :notify)` expects. Committed listener config has `protocol_handlers: []`.
- `PluginLoader.load/1` returns `{:ok, %{ids, registrations, children}}`. It does not start applications. Committed config has `:alchemy_runtime, :plugins` equal to `[]`, which `apps/alchemy_runtime/test/plugin_list_test.exs` asserts.
- In `:test`, `config/runtime.exs` sets `:alchemy_core, :mud_port` from `MUD_PORT` and the listener `port` to `0`. `MUD_PORT` and `DB_PORT` have no defaults.
- `apps/alchemy_core/test/support` (`AlchemyCore.TestPipeline`, `AlchemyCore.TestSession`, `AlchemyCore.TestProtocol.Line`) is compiled only for `MIX_ENV=test`. `AlchemyCore.DependencyGraphTest` forbids names starting with `alchemy_protocol_`. It does not forbid `:alchemy_charset`, so S1 checks the core and telnet `.app` graphs from the plugin side.
- `AlchemyTelnet.QMethod` is a pure module. `:us` is the side we `WILL`/`WONT` and the peer answers `DO`/`DONT`. `:him` is the side we `DO`/`DONT` and the peer answers `WILL`/`WONT`. `request(q, :us, 42, :enable)` emits `{:will, 42}`. `request(q, :him, 42, :enable)` emits `{:do, 42}`. `timeout/3` clears only `:wantyes` and `:wantno`; `:yes` and `:no` stay as they are. A negative verb while `:yes` goes straight to `{:no, :empty}` and emits the disable. This handler never calls `request(..., :disable)`, so it never has to finish `:wantno` inside the callback.
- `AlchemyTelnet.TestPeer` is the live-boot pattern: parent code paths, copy of the core/runtime/db env, deep-merge of listener overrides, `:plugins` set last, `ensure_all_started(:alchemy_core)`, always `:peer.stop/1`.
- The default session is `AlchemyCore.Session.Noop`, which discards frames and returns no messages. A live test that only overrides `protocol_handlers` cannot see a charset frame, and Noop cannot be the thing that emits `ACCEPTED`.

### Assumptions to verify (Task 1)

- **A1.** An `in_umbrella` dependency is compiled in the parent's `MIX_ENV`, so `AlchemyCore.TestPipeline` and `AlchemyTelnet.QMethod` are available to `apps/alchemy_charset` tests. Task 1 proves it with `MIX_ENV=test mix compile --warnings-as-errors` and a test that references `AlchemyCore.TestPipeline`.
- **A2.** Umbrella `mix test` runs one app at a time, so S12 and the other live-boot tests never bind `MUD_PORT` together. S12 still checks that the port is free and fails with a clear message when it is not.

### Decision: offer `WILL 42`, then `DO 42`

`init/1` always calls `QMethod.request(q, :us, 42, :enable)` and then `QMethod.request(q, :him, 42, :enable)`. The connection's first bytes are `IAC WILL 42` and then `IAC DO 42`. There is no `:offer` option.

RFC 2066 lets a side send `REQUEST` only after it has sent `WILL CHARSET` and received `DO CHARSET`. A peer may send `REQUEST` only after it has sent `WILL CHARSET` and received our `DO CHARSET`. Offering one side alone makes one of S3 or S7 impossible.

`negotiate/2` calls `QMethod.inbound/3` with `accept?` true for `WILL`, `WONT`, `DO`, and `DONT`. Both directions are accepted. On `{:timeout, 42}`, call `QMethod.timeout/3` for `:us` and then `:him` (a `:yes` side stays `:yes`), set the request latch below to `:none`, and return no bytes.

| Event | Side before the call | What the handler returns | Side after |
|---|---|---|---|
| `{:do, 42}` | `:us` `:wantyes` | `[]`, plus `REQUEST` when the rule below says so | `:us` `{:yes, :empty}` |
| `{:do, 42}` | `:us` `:yes` | handler not called; core stays silent | `:us` `{:yes, :empty}` |
| `{:do, 42}` | `:us` `:no` (after a refusal or timeout) | `{:will, 42}`, plus `REQUEST` when both sides are now `:yes` and the latch is `:none` | `:us` `{:yes, :empty}` |
| `{:dont, 42}` | `:us` `:wantyes` | `[]`; latch `:none`; no frame | `:us` `{:no, :empty}` |
| `{:dont, 42}` | `:us` `:yes` | `{:wont, 42}`, which core suppresses because it already queued one `WONT`; latch `:none`; no frame | `:us` `{:no, :empty}` |
| `{:dont, 42}` | `:us` `:no` | handler not called | silence |
| `{:will, 42}` | `:him` `:wantyes` | `[]`, plus `REQUEST` when both sides are now `:yes` and the latch is `:none` | `:him` `{:yes, :empty}` |
| `{:will, 42}` | `:him` `:yes` | handler not called; core stays silent | `:him` `{:yes, :empty}` |
| `{:will, 42}` | `:him` `:no` | `{:do, 42}`, plus `REQUEST` when both sides are now `:yes` and the latch is `:none` | `:him` `{:yes, :empty}` |
| `{:wont, 42}` | `:him` `:wantyes` | `[]`; latch `:none`; no frame | `:him` `{:no, :empty}` |
| `{:wont, 42}` | `:him` `:yes` | `{:dont, 42}`, which core suppresses because it already queued one `DONT`; latch `:none`; no frame | `:him` `{:no, :empty}` |
| `{:wont, 42}` | `:him` `:no` | handler not called | silence |
| `{:timeout, 42}` | whichever side is still `:wantyes` | `[]` from `QMethod.timeout/3` on `:us` and `:him`; latch `:none`; no frame | that side `{:no, :empty}` |

When `notify` is set, an owned negotiate event sends `{:alchemy_charset, :negotiated, event, %{us: QMethod.state(q, :us, 42), him: QMethod.state(q, :him, 42)}}` after the state update. Events core swallows produce no message.

Rejected: offering only `DO 42`, as NAWS does. The server would not have sent `WILL`, so RFC 2066 forbids it from sending `REQUEST`.

Rejected: offering only `WILL 42`. The peer would not have received `DO`, so a peer `REQUEST` (S7, S12) would be illegal and this server would have no basis to answer it.

Rejected: an optional `:offer` list, as on `AlchemyTelnet.Handler`. AC3 requires this handler to offer CHARSET and then send `REQUEST`.

### Decision: the server sends the first `REQUEST`

Charset commands are the RFC 2066 bytes: `REQUEST` 1, `ACCEPTED` 2, `REJECTED` 3, `TTABLE-IS` 4, `TTABLE-REJECTED` 5, `TTABLE-ACK` 6, `TTABLE-NAK` 7.

The handler keeps `request` as `:none`, `:outstanding`, or `:settled`. It starts at `:none`.

The preferred list is exactly `UTF-8`, then `US-ASCII`. The separator is the space byte `0x20`. The payload is `<<1, 32, "UTF-8", 32, "US-ASCII">>`. On the wire that is `IAC SB 42` plus that payload plus `IAC SE`.

Append that `{:subnegotiation, 42, payload}` to the `negotiate/2` return value on the callback that first makes both `:us` and `:him` `{:yes, _}` while `request` is `:none`. Then set `request` to `:outstanding`. One enablement sends one `REQUEST`. A `WONT`, `DONT`, or `{:timeout, 42}` sets the latch back to `:none`, so a later re-enable sends a fresh `REQUEST`. `ACCEPTED`, `REJECTED`, and a declined `TTABLE-*` set it to `:settled`, and a settled option does not send another `REQUEST` until it is disabled.

A peer `REQUEST` is answered only when both sides are `{:yes, _}`:

| Latch when the peer `REQUEST` arrives | Wire reply | Latch after | Session frame |
|---|---|---|---|
| `:outstanding` (our `REQUEST` is still open) | `REJECTED` (`<<3>>`) | stays `:outstanding` | none |
| `:none` or `:settled`, and some name matches the preferred list | `ACCEPTED` plus the peer's exact spelling of the first matching name | `:settled` | one `:agreed` frame, canonical name |
| `:none` or `:settled`, and no name matches | `REJECTED` | unchanged (`:none` stays `:none`, `:settled` stays `:settled`) | one `:rejected` frame |

"First matching name" follows the peer's list order. RFC 2066 says that when both `REQUEST`s are in flight the server rejects the client's. S7's overlap cases therefore settle our `REQUEST` with `REJECTED` before sending the peer `REQUEST`. S12 does the same, then sends the peer `REQUEST` and reads `ACCEPTED`.

A `REQUEST` that arrives while either side is not `:yes` is consumed with an empty frame list and no reply.

Our own `REQUEST` does not include `[TTABLE ]`. A peer `REQUEST` whose payload contains the bytes `"[TTABLE "` or `"[ttable "` is declined with `REJECTED`, a `:rejected` frame, and no agreed name. The handler never sends `TTABLE-IS`.

`TTABLE-IS`, `TTABLE-ACK`, and `TTABLE-NAK` (any payload whose first byte is 4, 6, or 7) are declined with `TTABLE-REJECTED` (`<<5>>`). If `request` was `:outstanding`, it becomes `:settled`. Emit one `:rejected` frame. Do not send another `REQUEST`. An inbound `TTABLE-REJECTED` (first byte 5) emits the same `:rejected` frame and settles an outstanding request, and it sends nothing back.

`ACCEPTED` and `REJECTED` are responses to our `REQUEST`. They produce a wire reply only when we are the side that received a peer `REQUEST`, which is the table above. An `ACCEPTED` whose name matches the preferred list while `request` is `:outstanding` emits one `:agreed` frame and sets the latch to `:settled`. A `REJECTED` (`<<3>>`, no name) while `request` is `:outstanding` emits one `:rejected` frame and sets the latch to `:settled`. Neither sends a second `REQUEST`.

Rejected: letting the peer send the only `REQUEST`. AC3 requires the handler to send one, with `UTF-8` first, once CHARSET is enabled.

Rejected: sending `REQUEST` as soon as `:us` alone is `:yes`. A peer who answers `DO` and refuses with `WONT` would still have been sent a `REQUEST`, which breaks AC2.

Rejected: answering a peer `REQUEST` with `ACCEPTED` while ours is outstanding. RFC 2066 requires the server to reject that simultaneous request, and our `REQUEST` stays the one the client must answer.

### Decision: the session frame distinguishes agreed, rejected, and unknown

`decode/2` emits a frame only when a CHARSET subnegotiation ends in agreement or in an explicit refusal.

| Outcome | Frame |
|---|---|
| Agreement (`ACCEPTED` of one of our names, or our `ACCEPTED` of a peer name) | `{:charset, %{status: :agreed, name: name}}` |
| `REJECTED` of our outstanding `REQUEST`, our `REJECTED` of a peer `REQUEST` that is not simultaneous, or a declined `TTABLE-*` | `{:charset, %{status: :rejected, name: nil}}` |
| Not yet agreed, option refused, malformed body, or a simultaneous peer `REQUEST` | no frame |

`name` on an `:agreed` frame is the canonical binary `"UTF-8"` or `"US-ASCII"`. It is never `nil`, never `:rejected`, and never `:unknown`.

The session's current charset is the `name` of the latest `:agreed` frame, or unknown when no `:agreed` frame has arrived. A `:rejected` frame does not clear that name. Frames already delivered stay delivered. Disabling the option with `WONT` or `DONT` publishes no frame.

`decode/2` returns `{:frames, frames, state}` for every `{:subnegotiation, 42, _}`, including when `frames` is `[]`. `{:line, _}`, `{:command, _}`, and `{:subnegotiation, other, _}` return `{:pass, state}`.

Rejected: `{:charset, "UTF-8"}` with no status. A refusal would then have to reuse the same tuple or publish nothing, and a published `nil` would look like a charset name.

Rejected: emitting `%{status: :unknown, name: nil}` before agreement or on `WONT`. Unknown is the absence of an `:agreed` frame. Emitting it would be the same announcement as a refusal unless a third status existed, and AC5's refusal path publishes no charset name.

Rejected: putting the charset on `Connection.info/1`. That edits `apps/alchemy_core`.

### Decision: ASCII case-fold, no aliases

Match a charset token to the preferred list with `String.downcase/1` on both sides. `"utf-8"` and `"UTF-8"` match `"UTF-8"`. `"us-ascii"` matches `"US-ASCII"`. `"utf8"`, `"UTF8"`, and `"ISO-8859-1"` do not match.

The `:agreed` frame always uses the canonical spelling from the preferred list. The `ACCEPTED` body we send uses the peer's token bytes unchanged, which is what RFC 2066 requires (`identical to one of the character sets in the CHARSET REQUEST`).

A token is one or more bytes in `0x21..0x7E`. `String.split(rest, <<sep>>, trim: true)` splits a peer `REQUEST` after its separator byte. The separator the peer chose may be any byte in `0x20..0x7E` except that a `0xFF` separator is malformed. Our own separator is space.

Rejected: exact byte match only. RFC 2066 says case is not significant, and S4 includes `utf-8`.

Rejected: an alias table (`utf8`, `cp65001`, a leading `x-`). The task has no registry beyond the two names this handler offers.

### Decision: do not unescape `IAC`

The parser has already turned `IAC IAC` into `0xFF` inside the payload. The handler treats `0xFF` as an illegal name byte. A payload that contains it, including `<<2, 255, "UTF-8">>`, is malformed: `{:frames, [], state}`, no wire reply, and the request latch unchanged. The handler does not scan for `IAC` and does not delete `0xFF`.

Outbound quoting happens once, inside `AlchemyCore.Telnet.Encoder.command/2`, for every subnegotiation this handler sends.

Rejected: unescaping again in the handler. That turns a quoted `0xFF` plus the following name bytes into a false `ACCEPTED "UTF-8"`.

### Decision: peer replies leave `decode/2` through `Connection.push/2`

`decode/2` cannot return negotiation output. When the handler must send `ACCEPTED`, `REJECTED`, or `TTABLE-REJECTED`, it updates its state, returns the session frames, and defers the bytes:

```elixir
conn = self()
spawn(fn -> AlchemyCore.Connection.push(conn, {:charset_reply, payload}) end)
```

`payload` is the subnegotiation body without `IAC SB 42` and without `IAC SE` (`<<2, name::binary>>`, `<<3>>`, or `<<5>>`). `encode/2` matches `{:charset_reply, payload}` and returns `{:ok, AlchemyCore.Telnet.Encoder.command(:subnegotiation, {42, payload}), state}`. Every other message returns `:pass`. The handler does not define `output_transform/1`.

The session frame is delivered before the spawned push runs. Tests assert the frame with `assert_receive` after `send_bytes/2` returns, then `recv` the reply. The push is one write once the connection is idle.

The server's own `REQUEST` does not use this path. It is returned from `negotiate/2`.

Rejected: editing `decode/2` so it returns negotiation output. That edits `apps/alchemy_core`.

Rejected: having the session return the reply message. `AlchemyCore.Session.Noop` and `AlchemyCore.TestSession` return no messages, so S7 and S12 would not put `ACCEPTED` on the wire.

Rejected: `GenServer.call` of `Connection.push/2` directly inside `decode/2`. The connection is the caller, and the call deadlocks.

### Decision: S12 uses a peer and a capturing session

S12 follows `AlchemyTelnet.TestPeer`, with `:plugins` set to `[:alchemy_charset]` and this listener override:

```elixir
[port: mud_port, connection: [protocol_handlers: [:charset], session: AlchemyCharset.TestCapture]]
```

`mud_port` is `Application.fetch_env!(:alchemy_core, :mud_port)` and the test asserts it equals `String.to_integer(System.fetch_env!("MUD_PORT"))`. The connect target is that variable. No numeric port appears in the test.

`AlchemyCharset.TestCapture` lives in `apps/alchemy_charset/test/support`. It implements `Alchemy.Session`, stores frames in a named `Agent`, and exposes `start_link/0` and `frames/0`. It returns no output messages. The peer callback starts the agent before `:gen_tcp.connect` and reads frames with `:peer.call`. Poll for up to one second. Registration metadata is `[]`, so this boot does not set `notify`.

Rejected: observing the charset through `Connection.info/1`. That map has no frame.

Rejected: adding `:alchemy_charset` to the committed plugin list. `:test` binds port 0 anyway, `plugin_list_test.exs` requires an empty list, and a default-on protocol plugin is outside this task.

### Package and interfaces

**App.** `apps/alchemy_charset/mix.exs` follows `apps/alchemy_telnet/mix.exs`:

- `app: :alchemy_charset`;
- `elixirc_paths(:test)` is `["lib", "test/support"]`;
- `env: [plugin_manifest: AlchemyCharset.Manifest]`;
- deps are `{:alchemy_core, in_umbrella: true}` and `{:alchemy_telnet, in_umbrella: true}`;
- no `mod:`, no child processes, no hex dependency.

The root `mix.exs` releases stay as they are. Umbrella discovery picks the new directory up from `apps_path`.

**Manifest.** `AlchemyCharset.Manifest` (`@behaviour Alchemy.Plugin`):

```elixir
%Alchemy.Plugin.Manifest{
  id: :charset,
  version: "0.1.0",
  contract_version: Alchemy.Plugin.contract_version(),
  requires: [],
  registrations: [
    %Alchemy.Plugin.Registration{
      type: :protocol_handlers,
      key: :charset,
      owner: :charset,
      module: AlchemyCharset.Handler,
      contract_version: Alchemy.Plugin.contract_version(),
      metadata: []
    }
  ]
}
```

`requires` stays empty. `AlchemyTelnet.QMethod` is a library call, and S12 boots with only `:alchemy_charset` in `:plugins`.

**Handler.** `AlchemyCharset.Handler`:

- `options/0` returns `[42]`.
- `init/1` takes a keyword list. `:notify` is a pid or `nil` (default `nil`). State is `%{q: QMethod.t(), notify: pid() | nil, request: :none, agreed: nil}`. `agreed` is the last canonical name, or `nil`. It is not a query API. The returned outputs are `{:will, 42}` and then `{:do, 42}`.
- `negotiate/2` handles option 42 as in the verb table and the `REQUEST` rule. For any other event it returns `{:ok, state, []}`.
- `decode/2` and `encode/2` behave as in the frame, case, IAC, and reply decisions. A new `:agreed` frame stores that canonical name in `agreed`. A `:rejected` frame leaves `agreed` unchanged.

**Malformed bodies.** For `{:subnegotiation, 42, payload}`, return `{:frames, [], state}`, send nothing, and leave `request` unchanged when:

- `payload` is `<<>>`;
- the first byte is outside `1..7` (including a leading `0xFF`);
- the command is `REQUEST` (1) and there is no separator byte, or the separator byte is `0xFF`;
- the command is `ACCEPTED` (2) and the name is empty, contains a byte outside `0x21..0x7E`, or does not case-fold onto the preferred list;
- any peer-list token contains a byte outside `0x21..0x7E`.

A well-formed peer `REQUEST` with no remaining tokens after the split is a refusal, not a malformed body: reply `REJECTED` when the option is enabled.

**Test support.**

- `AlchemyCharset.TestSibling` owns option 201, accepts `DO 201` with `WILL 201`, and returns `{:frames, [{:sibling_sb, bin}], opts}` for `{:subnegotiation, 201, bin}`. Any other subnegotiation is passed through and, when `notify` is set, reported as `{:sibling, :saw, event}` so S9 can see a leaked option-42 body.
- `AlchemyCharset.TestCapture` and `AlchemyCharset.TestPeer.with_live_peer/2` are as in the S12 decision. The peer copies the env of `:alchemy_core`, `:alchemy_runtime`, `:logger`, `:ecto`, `:ecto_sql`, `:postgrex`, and `:db_connection`.

### Invariants

- `apps/alchemy_core/**`, `apps/alchemy_telnet/**`, `config/**`, and `apps/alchemy_runtime/test/plugin_list_test.exs` are untouched. `mix.lock` changes only if Mix rewrites it. No new hex package is added.
- The compiled `:alchemy_core` and `:alchemy_telnet` application graphs do not reach `:alchemy_charset`.
- `options/0` is exactly `[42]`. The handler never answers, consumes, or rewrites an event for another option.
- Startup output is `IAC WILL 42` then `IAC DO 42`, and nothing else.
- A `REQUEST` goes out only from `negotiate/2`, only when both Q-method sides are `{:yes, _}` and the latch is `:none`, and only once per such enablement. `UTF-8` is first. The separator is space.
- An `:agreed` frame carries a canonical name. A `:rejected` frame carries `name: nil`. Unknown is no frame. A `:rejected` frame does not clear `agreed`.
- The handler does not unescape `IAC`. It does not raise on a binary payload or an owned verb.
- The handler never sends `TTABLE-IS`, and it never defines `output_transform/1`.
- S12 reads `MUD_PORT`. Every other test uses `:test_transport` and binds nothing.
- The committed plugin list stays `[]`. The README gains one appended CHARSET subsection and no other edit.
- Existing T2, T3, and T6 tests stay green.

### Commands and setup

From the umbrella root, with `.env.worktree` sourced:

1. `bin/setup` when the worktree database is not already up.
2. `set -a; . ./.env.worktree; set +a; mix test`.
3. `MIX_ENV=test mix compile --warnings-as-errors`.
4. `mix format --check-formatted`.

`test_helper.exs` calls `Alchemy.TestSupport.setup_database!([])` through `apply/3`, the same way `apps/alchemy_telnet` does. CHARSET has no migrations. That helper refuses a non-local database and is safe to run more than once. Postgres on `DB_PORT` is required because booting `:alchemy_core` starts `Alchemy.Repo`. Tests read `DB_PORT` and `MUD_PORT` from the environment. No test hard-codes a port.

S11 is `@moduletag :docs`. Task 2 runs `mix test --exclude docs`. Task 3 runs `mix test` with the tag included. The tag is not excluded in `test_helper.exs`.

## Waves

Three waves:

1. Task 1 scaffolds the app and writes every failing scenario test, S1–S12.
2. Task 2 implements the manifest and the handler.
3. Task 3 appends the README subsection.

### Task 1. Scaffold `apps/alchemy_charset` and write failing tests for S1–S12
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_charset/mix.exs, apps/alchemy_charset/.formatter.exs, apps/alchemy_charset/test/test_helper.exs, apps/alchemy_charset/test/support/test_peer.ex, apps/alchemy_charset/test/support/fixtures.ex, apps/alchemy_charset/test/charset_registration_test.exs, apps/alchemy_charset/test/charset_negotiation_test.exs, apps/alchemy_charset/test/charset_request_test.exs, apps/alchemy_charset/test/charset_accepted_test.exs, apps/alchemy_charset/test/charset_rejected_test.exs, apps/alchemy_charset/test/charset_ttable_test.exs, apps/alchemy_charset/test/charset_peer_request_test.exs, apps/alchemy_charset/test/charset_malformed_test.exs, apps/alchemy_charset/test/charset_coexistence_test.exs, apps/alchemy_charset/test/charset_core_regression_test.exs, apps/alchemy_charset/test/charset_documentation_test.exs, apps/alchemy_charset/test/charset_live_boot_test.exs, mix.lock
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12

Create the app skeleton under "Package and interfaces": `mix.exs`, `.formatter.exs` (`import_deps: [:alchemy_core]`), and `test_helper.exs`. Add no modules under `lib/`. Tests reach `AlchemyCharset.Manifest` and `AlchemyCharset.Handler` through `Module.concat` and `apply/3`, so `MIX_ENV=test mix compile --warnings-as-errors` passes while every new test fails at runtime.

`test/support/fixtures.ex` holds `AlchemyCharset.TestSibling` and `AlchemyCharset.TestCapture`. `test/support/test_peer.ex` holds `AlchemyCharset.TestPeer.with_live_peer/2`.

Pipeline tests use `AlchemyCore.TestPipeline.open(:test_transport, ...)` and `session: {AlchemyCore.TestSession, notify: self()}`. Handlers are `[{handler, notify: self()}]` unless a scenario says otherwise. `handler` is `Module.concat([AlchemyCharset, Handler])`.

Every connection's first output is two recvs: `<<255, 251, 42>>` (`IAC WILL 42`) and then `<<255, 253, 42>>` (`IAC DO 42`). Drain both before other assertions. Silence is `assert {:timeout, _} = catch_exit(TestPipeline.recv(wire, 200))`. The `REQUEST` binary is `<<255, 250, 42, 1, 32, "UTF-8", 32, "US-ASCII", 255, 240>>`.

`charset_documentation_test.exs` is `@moduletag :docs`.

| Id | Assertions |
|---|---|
| S1 | `manifest/0` has `id: :charset`, `version: "0.1.0"`, `requires: []`, and `contract_version == Alchemy.Plugin.contract_version()`. `PluginLoader.load([:alchemy_charset])` returns `{:ok, snap}` with one registration: `type: :protocol_handlers`, `key: :charset`, `owner: :charset`, `module` the handler, and `options/0 == [42]`. Walk the compiled `.app` graphs of `:alchemy_core` and `:alchemy_telnet` the way `dependency_graph_test.exs` walks `applications`, `included_applications`, and `optional_applications`, and assert `:alchemy_charset` is in neither. |
| S2 | Case A: drain `WILL`/`DO`, send `IAC DO 42`, assert 200 ms of silence and notify `%{us: {:yes, :empty}, him: {:wantyes, :empty}}`, and `Connection.info(conn).options[42].local == :yes`. Then send `IAC WILL 42`, recv exactly the `REQUEST` binary, notify both sides `{:yes, :empty}`, and `options[42].remote == :yes`. A second `DO` and a second `WILL` are silent and produce no notify. Case B, fresh connection: after the offer, send `IAC DONT 42` and `IAC WONT 42`. Both are silent, both sides notify `{:no, :empty}`, `local` and `remote` are `:no`, and no `REQUEST` byte `1` is received. Two further `DONT`/`WONT` pairs are silent. Send `IAC SB 42 ACCEPTED "UTF-8" IAC SE` and `refute_receive` a `{:charset, _}` frame. Then send `IAC DO 42` and recv exactly one `IAC WILL 42`; send `IAC WILL 42` and recv exactly one `IAC DO 42` followed by exactly one `REQUEST`. Case C: drain the offer, send `IAC DO 42` (silence, local `:yes`) and `IAC WONT 42` (silence, remote `:no`). `refute` a `REQUEST` for 200 ms. Case D: enable as in case A through the `REQUEST`, then send `IAC WONT 42` and recv exactly one `IAC DONT 42` (`<<255, 254, 42>>`), remote `:no`, notify him `{:no, :empty}`, and `refute_receive` a `{:charset, _}`. A following `ACCEPTED "UTF-8"` produces no frame and no second `REQUEST`. |
| S3 | Enable with `DO` then `WILL`, as in S2 case A. The single recv after `WILL` equals the `REQUEST` binary. Decode that binary enough to assert command byte `1`, separator `32`, and the list `["UTF-8", "US-ASCII"]` in that order. A 200 ms recv times out (no second `REQUEST`). |
| S4 | On one connection, enable and recv the `REQUEST`, then send `IAC SB 42 <<2, "UTF-8">> IAC SE`. Assert exactly one `{:session_frame, conn, {:charset, %{status: :agreed, name: "UTF-8"}}}` and `refute_receive` a second `{:charset, _}`. On a second connection, `ACCEPTED "US-ASCII"` yields `name: "US-ASCII"`. On a third, `ACCEPTED "utf-8"` yields `name: "UTF-8"`. Also call `decode/2` directly, after `init/1` and both enabling `negotiate/2` calls, with `{:subnegotiation, 42, <<2, "utf-8">>}` and assert that same `:agreed` frame. |
| S5 | Handlers are the charset handler, then `{AlchemyCore.TestProtocol.Line, notify: self()}`. Enable and recv the `REQUEST`. Send `IAC SB 42 <<3>> IAC SE`. Assert exactly one `{:charset, %{status: :rejected, name: nil}}`. `refute_receive` a frame whose `status` is `:agreed` or whose `name` is a binary. A 200 ms recv times out. Send `"ping\r\n"` and assert `{:test_line, "ping"}`. |
| S6 | Three connections, each enabled with the `REQUEST` still outstanding. Send `TTABLE-IS` (`<<4, 1>>`), `TTABLE-ACK` (`<<6>>`), and `TTABLE-NAK` (`<<7>>`) as the SB payload. Each replies with `<<255, 250, 42, 5, 255, 240>>`, emits one `:rejected` frame, emits no `:agreed` frame, stays open, and sends no second `REQUEST` within 200 ms. A later `"ping\r\n"` with the Line handler still yields `{:test_line, "ping"}`. On a fourth connection, settle the server `REQUEST` with `REJECTED`, then send a peer `REQUEST` whose payload is `<<1, "[TTABLE ", 1, 32, "UTF-8">>`. Assert wire `REJECTED` (`<<255, 250, 42, 3, 255, 240>>`), one `:rejected` frame, and no `:agreed` frame. |
| S7 | Each case uses a fresh connection: enable, recv the server `REQUEST`, send `REJECTED`, and assert the `:rejected` frame, so the latch is `:settled`. Then send a peer `REQUEST` and recv the reply. (1) Payload `<<1, 32, "utf-8">>` replies `<<255, 250, 42, 2, "utf-8", 255, 240>>` and one `:agreed` frame named `"UTF-8"`. (2) Payload `<<1, 32, "KOI8-R", 32, "us-ascii">>` replies `ACCEPTED` plus the bytes `us-ascii`, and the frame name is `"US-ASCII"`. (3) Payload `<<1, 32, "KOI8-R">>` replies `REJECTED` and one `:rejected` frame, and `refute_receive` an `:agreed` frame. (4) Simultaneous, on a connection that does not answer the server `REQUEST`: send peer `REQUEST` `<<1, 32, "UTF-8">>`, recv `REJECTED`, `refute_receive` any `{:charset, _}`, then send `ACCEPTED "UTF-8"` and assert the `:agreed` frame named `"UTF-8"`. |
| S8 | Handlers are the charset handler, then `AlchemyCore.TestProtocol.Line`. Enable and recv the `REQUEST`. Send each of these as its own SB and assert no `{:charset, _}` and no crash: empty (`IAC SB 42 IAC SE`); `ACCEPTED "UT"`; `REQUEST` with no separator (`<<1>>`); separator `0xFF` (`<<1, 255, "UTF-8">>`); unknown command `<<9>>`; wire `IAC SB 42 ACCEPTED IAC IAC "UTF-8" IAC SE`, which the parser delivers as `<<2, 255, "UTF-8">>`. Also call `decode/2` directly with that already-unescaped payload and assert `{:frames, [], _}`. Then send `ACCEPTED "UTF-8"` and `"ping\r\n"`. Assert the `:agreed` frame named `"UTF-8"` and `{:test_line, "ping"}`. |
| S9 | `PluginLoader.load([:alchemy_charset, :alchemy_telnet])` returns two `:protocol_handlers` registrations, keys `:charset` and `:telnet_baseline`, whose `options/0` lists are disjoint. Pipeline handlers, charset first: charset, `AlchemyTelnet.Handler`, and `AlchemyCharset.TestSibling`, each with `notify: self()`. Drain only `WILL 42` and `DO 42`. Send `IAC DO 0` → `IAC WILL 0`; `IAC DO 3` → `IAC WILL 3`; `IAC DO 6` → `IAC WILL 6 IAC WONT 6`; `IAC DO 201` → `IAC WILL 201` and `{:sibling, :negotiated, {:do, 201}}`. After those four exchanges, `refute_receive {:alchemy_charset, _, _, _}`. Enable charset (`DO 42`, `WILL 42`) and recv the `REQUEST`; charset notify shows both sides `{:yes, :empty}`. Send `IAC SB 201 "a" IAC IAC "b" IAC SE` and assert `{:sibling_sb, <<"a", 255, "b">>}` plus no further charset notify. Send `ACCEPTED "UTF-8"`, assert the `:agreed` frame, and `refute_receive {:sibling, :saw, {:subnegotiation, 42, _}}`. |
| S10 | `async: true`. Handlers: charset, telnet, `AlchemyCore.TestProtocol.Line`, `AlchemyCharset.TestSibling`, each notified. (a) Drain `WILL 42` and `DO 42` on a split connection and a control connection. Write `IAC DO 0` plus `IAC SB 201 "a" IAC IAC "b" IAC SE` one byte at a time versus one write. Both reply `IAC WILL 0` and both deliver `{:sibling_sb, <<"a", 255, "b">>}`. Then enable charset and write `ACCEPTED "UTF-8"` one byte at a time versus one write; both deliver `{:charset, %{status: :agreed, name: "UTF-8"}}`. (b) Write `<<"x", 255, 255, "y\r\n">>` and assert `{:test_line, <<"x", 255, "y">>}`. (c) `max_frame_bytes: 1_024`, `oversize_policy: :truncate`. A 4 KiB SB for option 201 yields one 1 024-byte `{:sibling_sb, _}`, and a later line still arrives. A 4 KiB SB for option 42 yields no `{:charset, _}` frame, and a later line still arrives. (d) Send `IAC DO 99` three times and receive `IAC WONT 99` each time. Send `IAC WILL 99` three times and receive `IAC DONT 99` each time. Send `IAC DONT 99` and `IAC WONT 99` and assert silence. No `{:alchemy_charset, _, _, _}` and no `{:alchemy_telnet, _, _, _}` for option 99. |
| S11 | `@moduletag :docs`. Do not edit `plugin_list_test.exs`. From `Path.expand("../../..", __DIR__)`, read `config/config.exs` and `config/runtime.exs` and assert neither contains `alchemy_charset`. Assert `config/config.exs` contains `protocol_handlers: []`. Assert `Application.fetch_env(:alchemy_runtime, :plugins) == {:ok, []}`. Read `README.md` from that same root, split on the heading `### CHARSET (option 42)`, and assert the section after it contains `:alchemy_charset`, `:charset`, and `protocol_handlers`. |
| S12 | `async: false`. Read `mud_port`, assert it equals `String.to_integer(System.fetch_env!("MUD_PORT"))`, listen and close it to prove it is free. `with_live_peer` uses the override in the S12 decision. Assert `ensure_all_started` returned `{:ok, _}`. Start `AlchemyCharset.TestCapture` inside the peer, then `:gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)`. Read until the buffer contains `<<255, 251, 42>>` and then `<<255, 253, 42>>` (two writes; do not assume one recv). Send `<<255, 253, 42>>` and `<<255, 251, 42>>`. Read until the `REQUEST` binary is present. Send `IAC SB 42 <<3>> IAC SE`, then send `IAC SB 42 <<1, 32, "UTF-8">> IAC SE`. Read until `<<255, 250, 42, 2, "UTF-8", 255, 240>>` is present. Poll `:peer.call` on `frames/0` for up to one second and assert the frames include `{:charset, %{status: :agreed, name: "UTF-8"}}`. |

Finish with `MIX_ENV=test mix compile --warnings-as-errors` passing (this proves A1) and every new test failing. Commit `mix.lock` only if Mix changed it. Do not edit `apps/alchemy_core`, `apps/alchemy_telnet`, `config`, or `apps/alchemy_runtime/test/plugin_list_test.exs`.

### Task 2. Implement the CHARSET manifest and handler
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_charset/lib/alchemy_charset/manifest.ex, apps/alchemy_charset/lib/alchemy_charset/handler.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S12

Implement `AlchemyCharset.Manifest` and `AlchemyCharset.Handler` as specified under "Package and interfaces" and the decisions above. Build the server `REQUEST` in `negotiate/2`. Defer `ACCEPTED`, `REJECTED`, and `TTABLE-REJECTED` with the spawned `Connection.push/2`. Do not unescape `IAC`. Map case with `String.downcase/1` onto `UTF-8` and `US-ASCII` only.

Change nothing under `apps/alchemy_core`, `apps/alchemy_telnet`, `config`, or `apps/alchemy_runtime`. Do not edit Task 1 tests. A failing assertion is a handler bug.

Run `set -a; . ./.env.worktree; set +a; mix test --exclude docs`, `MIX_ENV=test mix compile --warnings-as-errors`, and `mix format --check-formatted`. S1–S10, S12, and the existing T2, T3, and T6 suites must pass. S11 stays red until Task 3.

### Task 3. Document the CHARSET plugin
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 2
**Files:** README.md
**Covers:** S11

Append one self-contained subsection, `### CHARSET (option 42)`, at the end of `README.md`. Do not edit any earlier section, and do not assert section order in the test. Sibling T9, T10, T12, and T16 subsections may land in the same file; a conflict at the end is resolved by keeping each heading and its body intact.

The subsection covers:

- the `apps/alchemy_charset` app, plugin id `:charset`, registration key `:charset`, and option `[42]` only;
- how to enable it, off by default: add `:alchemy_charset` to `config :alchemy_runtime, :plugins` and `:charset` to `connection: [protocol_handlers: [...]]`. It can sit beside `:telnet_baseline`;
- the startup `IAC WILL 42` then `IAC DO 42`; both sides must reach `:yes` before the server sends one `REQUEST` (`UTF-8`, then `US-ASCII`, space separator); a `WONT` or `DONT` sends no `REQUEST`; a repeated positive verb is silent;
- the session frames `{:charset, %{status: :agreed, name: name}}` and `{:charset, %{status: :rejected, name: nil}}`, with unknown meaning no `:agreed` frame has arrived, and a `:rejected` frame leaving the last agreed name in place;
- ASCII case-folding onto those two canonical names, with no aliases, and an `ACCEPTED` reply that keeps the peer's spelling;
- a peer `REQUEST` answered with `ACCEPTED` or `REJECTED`, and a simultaneous peer `REQUEST` answered with `REJECTED` while the server's `REQUEST` stays open;
- `TTABLE-IS`, `TTABLE-ACK`, and `TTABLE-NAK` declined with `TTABLE-REJECTED`, and no translation of session text;
- malformed CHARSET bodies produce no frame and leave the connection up;
- `notify: pid` and the message `{:alchemy_charset, :negotiated, event, %{us: state, him: state}}`;
- that the plugin calls `AlchemyTelnet.QMethod` and does not change core parsing. Core already unescapes `IAC IAC` before the handler sees a payload.

Do not touch code or tests.

Run `set -a; . ./.env.worktree; set +a; mix test` so S11 runs with the rest of the suite.

## Risks

- **README collisions.** T9, T10, T12, and T16 add their own subsections. Task 3 only appends a headed block at the end of `README.md`. A merge that also appends keeps both blocks. S11 looks for `### CHARSET (option 42)` and does not care about order.
- **`decode/2` has no output channel.** Sending `ACCEPTED` by returning a frame, or by calling `Connection.push/2` on the connection process, drops the reply or deadlocks. S7 and S12 fail unless the spawned push and `encode/2` clause are both present. The server `REQUEST` must stay on the `negotiate/2` return path so it is ordered before any later peer reply.
- **Escaping the payload twice.** Core already removes `IAC IAC`. A second unescape turns S8's `<<2, 255, "UTF-8">>` into `ACCEPTED "UTF-8"` and publishes a false agreement. Outbound bytes go through `Encoder.command/2` once.
- **Empty `{:frames, [], _}` still consumes.** That is what keeps option 42 away from the sibling. Using it for a line or for option 201 would swallow S5's line and S9's sibling SB.
- **`WILL` and `DO` on every connect.** Both offers are unconditional, including for TCP clients that never negotiate. The offer timer is the existing `negotiation_timeout_ms`, and `{:timeout, 42}` only clears Q-method state and the request latch. A deployment that wants CHARSET registered but silent would need a later `:offer` opt this task does not add.
- **Simultaneous `REQUEST`.** S7 case 4 and S12 settle or reject in the RFC 2066 server direction. Accepting the peer list while our `REQUEST` is outstanding makes case 4 fail and can leave two subnegotiations active.
- **Assumption A1 fails.** If core or telnet test-support modules are missing from the charset code path, Task 1 copies the small driver it needs into `apps/alchemy_charset/test/support` rather than editing the other apps.
- **Port contention (A2).** S12 binds `MUD_PORT`, as do core's listener boot and the Telnet live boot. The precheck makes a collision fail immediately. The test must keep reading the port from the environment.

## Unresolved

None. The offer is `WILL` then `DO`, the server sends the first `REQUEST`, agreed and rejected are different frames, unknown is no frame, names case-fold onto `UTF-8` and `US-ASCII`, and the handler does not unescape `IAC`.
