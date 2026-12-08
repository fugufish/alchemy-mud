# Plan: Protocol plugin: CHARSET
**Status:** Approved
**Task:** T11 Protocol plugin: CHARSET (#11)
**PRD:** GitHub issue #11@c924524

## Global constraints

Source of truth: GitHub issue #11 (no acceptance criteria of its own), RFC 2066, and `qa-plan.md` @ `be128b6` (AC1–AC12, S1–S12). Every scenario is automated, and none is user-facing. No UX document, seed data, sign-off accounts, flags, or `.maestro/signoff/*.local.json` are needed.

**Scope.** Add one umbrella app, `apps/alchemy_charset`. It is a T2 plugin that registers one `:protocol_handlers` handler owning only CHARSET, option 42 (RFC 2066). Negotiation goes through `AlchemyTelnet.QMethod`. A finished charset subnegotiation becomes one session frame on the existing pipeline. The plugin does not transcode session text.

Out of scope:

- any edit under `apps/alchemy_core/**`, `apps/alchemy_telnet/**`, or `config/**` (parallel T9 MTTS, T10 NAWS, T12 ECHO, and T16 EOR tasks depend on those trees staying put), except the one additive `decode/2` return described under "Decision: replies are decode outputs" (amended after the merge-queue review of PR #68, with the user's approval);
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
- The output queue writes the first chunk immediately and holds later chunks until the transport reports `:sent`. Two init verbs therefore arrive as two `recv`s. The same split applies to `WILL 6` then `WONT 6`.
- `AlchemyCore.Telnet.Parser` turns `IAC IAC` into a single `0xFF` before it emits `{:subnegotiation, option, payload}`. A stray `IAC` inside SB aborts that SB and decodes the following byte as a normal command. `AlchemyCore.Telnet.Encoder.command(:subnegotiation, {option, payload})` quotes `0xFF` in the payload once, on the way out.
- `AlchemyCore.TcpListener` resolves each `:protocol_handlers` key through `PluginRegistry` and calls `init/1` with that registration's `metadata`. `metadata: []` is what `Keyword.get(opts, :notify)` expects. Committed listener config has `protocol_handlers: []`.
- `PluginLoader.load/1` returns `{:ok, %{ids, registrations, children}}`. It does not start applications. Committed config has `:alchemy_runtime, :plugins` equal to `[]`, which `apps/alchemy_runtime/test/plugin_list_test.exs` asserts.
- In `:test`, `config/runtime.exs` sets `:alchemy_core, :mud_port` from `MUD_PORT` and the listener `port` to `0`. `MUD_PORT` and `DB_PORT` have no defaults.
- `apps/alchemy_core/test/support` (`AlchemyCore.TestPipeline`, `AlchemyCore.TestSession`, `AlchemyCore.TestProtocol.Line`) is compiled only for `MIX_ENV=test`. `AlchemyCore.DependencyGraphTest` forbids names starting with `alchemy_protocol_`. It does not forbid `:alchemy_charset`, so S1 checks the core and telnet `.app` graphs from the plugin side.
- `AlchemyTelnet.QMethod` is a pure module. `:us` is the side we `WILL`/`WONT` and the peer answers `DO`/`DONT`. `:him` is the side we `DO`/`DONT` and the peer answers `WILL`/`WONT`. `request(q, :us, 42, :enable)` emits `{:will, 42}`. `request(q, :him, 42, :enable)` emits `{:do, 42}`. `timeout/3` clears only `:wantyes` and `:wantno`; `:yes` and `:no` stay as they are. A negative verb while `:yes` goes straight to `{:no, :empty}` and emits the disable. This handler never calls `request(..., :disable)`, so it never has to finish `:wantno` inside the callback.
- `AlchemyTelnet.TestPeer` is the live-boot pattern: parent code paths, copy of the core/runtime/db env, deep-merge of listener overrides, `:plugins` set last, `ensure_all_started(:alchemy_core)`, always `:peer.stop/1`. Overrides are `{app, key, value}` triples.
- The default session is `AlchemyCore.Session.Noop`, which discards frames and returns no messages. A live test that only overrides `protocol_handlers` cannot see a charset frame, and Noop cannot be the thing that emits `ACCEPTED`.

### Assumptions to verify (Task 1)

- **A1.** An `in_umbrella` dependency is compiled in the parent's `MIX_ENV`, so `AlchemyCore.TestPipeline`, `AlchemyCore.TestSession`, `AlchemyCore.TestProtocol.Line`, and `AlchemyTelnet.QMethod` are available to `apps/alchemy_charset` tests. Compile with `--warnings-as-errors` is not enough. Task 1 runs `set -a; . ./.env.worktree; set +a; mix test apps/alchemy_charset/test/charset_negotiation_test.exs`. That file calls `AlchemyCore.TestPipeline.open(:test_transport, ...)`. The run fails because the handler module is missing, and the failure is at that `open/2` call or after it. If that core test support is not available on the charset test path, Task 1 adds the three files below and points the pipeline tests at them. They are created only in this fallback. It does not edit `apps/alchemy_core`.
  - `apps/alchemy_charset/test/support/pipeline_driver.ex` (`AlchemyCharset.PipelineDriver`) replaces `AlchemyCore.TestPipeline`, with `open/2`, `send_bytes/2`, `recv/2`, and `conn_pid/1`.
  - `apps/alchemy_charset/test/support/test_session.ex` (`AlchemyCharset.TestSession`) replaces `AlchemyCore.TestSession`. It implements `Alchemy.Session`. With `notify: pid`, `handle_frame/2` sends `{:session_frame, conn, frame}` and returns no output messages.
  - `apps/alchemy_charset/test/support/line_handler.ex` (`AlchemyCharset.TestLine`) replaces `AlchemyCore.TestProtocol.Line`. `options/0` is `[230]`. `decode({:line, bin}, opts)` returns `{:frames, [{:test_line, bin}], opts}`. Every other event returns `{:pass, opts}`.
- **A2.** Umbrella `mix test` runs one app at a time, so S12 and the other live-boot tests never bind `MUD_PORT` together. S12 still checks that the port is free and fails with a clear message when it is not.

### Decision: offer `WILL 42`, then `DO 42`

`init/1` always calls `QMethod.request(q, :us, 42, :enable)` and then `QMethod.request(q, :him, 42, :enable)`. The connection's first bytes are `IAC WILL 42` and then `IAC DO 42`. There is no `:offer` option.

RFC 2066 §2 lets a side send `REQUEST` only after it has sent `WILL CHARSET` and received `DO CHARSET`. For this server that is `:us` `{:yes, _}`. A peer may send `REQUEST` only after it has sent `WILL CHARSET` and received our `DO CHARSET`. For this server that is `:him` `{:yes, _}`. The two gates are independent. Offering one side alone makes one of those directions impossible, so `init/1` still offers both.

`negotiate/2` calls `QMethod.inbound/3` with `accept?` true for `WILL`, `WONT`, `DO`, and `DONT`. Both directions are accepted. On `{:timeout, 42}`, call `QMethod.timeout/3` for `:us` and then `:him`. Each call clears a side that is `:wantyes` or `:wantno` and leaves a `:yes` or `:no` side unchanged, so both waiting Q-method sides reset. The event names no side. The request latch moves only with `:us`: set it to `:none` when `:us` was `:wantyes` or `:wantno` before this call, and leave it unchanged when `:us` is already `:yes` or `:no` (that firing is the `:him` offer timer). Return no bytes, and do not send a `REQUEST` from this callback even if `:us` is already `:yes`. A later transition into `:us` `:yes` can send one.

| Event | Side before the call | What the handler returns | Side after |
|---|---|---|---|
| `{:do, 42}` | `:us` `:wantyes` | `[]`, plus `REQUEST` when `:us` is now `:yes` and the latch is `:none` | `:us` `{:yes, :empty}` |
| `{:do, 42}` | `:us` `:yes` | handler not called; core stays silent | `:us` `{:yes, :empty}` |
| `{:do, 42}` | `:us` `:no` (after a refusal or timeout) | `{:will, 42}`, plus `REQUEST` when `:us` is now `:yes` and the latch is `:none` | `:us` `{:yes, :empty}` |
| `{:dont, 42}` | `:us` `:wantyes` | `[]`; latch `:none`; no frame | `:us` `{:no, :empty}` |
| `{:dont, 42}` | `:us` `:yes` | `{:wont, 42}`, which core suppresses because it already queued one `WONT`; latch `:none`; no frame | `:us` `{:no, :empty}` |
| `{:dont, 42}` | `:us` `:no` | handler not called | silence |
| `{:will, 42}` | `:him` `:wantyes` | `[]`; no `REQUEST` from this row | `:him` `{:yes, :empty}` |
| `{:will, 42}` | `:him` `:yes` | handler not called; core stays silent | `:him` `{:yes, :empty}` |
| `{:will, 42}` | `:him` `:no` | `{:do, 42}`; no `REQUEST` from this row | `:him` `{:yes, :empty}` |
| `{:wont, 42}` | `:him` `:wantyes` | `[]`; latch unchanged; no frame | `:him` `{:no, :empty}` |
| `{:wont, 42}` | `:him` `:yes` | `{:dont, 42}`, which core suppresses because it already queued one `DONT`; latch unchanged; no frame | `:him` `{:no, :empty}` |
| `{:wont, 42}` | `:him` `:no` | handler not called | silence |
| `{:timeout, 42}` | one or both sides `:wantyes` | `[]` from `QMethod.timeout/3` on `:us` and on `:him`; no frame. Latch `:none` only when `:us` was waiting; a `:him`-only timeout leaves the latch | both waiting sides `{:no, :empty}`; a `:yes` or `:no` side stays |

When `notify` is set, an owned negotiate event sends `{:alchemy_charset, :negotiated, event, %{us: QMethod.state(q, :us, 42), him: QMethod.state(q, :him, 42)}}` after the state update. Events core swallows produce no message.

Rejected: offering only `DO 42`, as NAWS does. The server would not have sent `WILL`, so RFC 2066 forbids it from sending `REQUEST`.

Rejected: offering only `WILL 42`. The peer would not have received `DO`, so a peer `REQUEST` (S7, S12) would have no enabled `:him` side to answer.

Rejected: an optional `:offer` list, as on `AlchemyTelnet.Handler`. AC3 requires this handler to offer CHARSET and then send `REQUEST`.

### Decision: the server sends the first `REQUEST`

Charset commands are the RFC 2066 bytes: `REQUEST` 1, `ACCEPTED` 2, `REJECTED` 3, `TTABLE-IS` 4, `TTABLE-REJECTED` 5, `TTABLE-ACK` 6, `TTABLE-NAK` 7.

The handler keeps `request` as `:none`, `:outstanding`, or `:settled`. It starts at `:none`. The latch tracks this server's own `REQUEST` only.

The preferred list is exactly `UTF-8`, then `US-ASCII`. The separator is the space byte `0x20`. The payload is `<<1, 32, "UTF-8", 32, "US-ASCII">>`. On the wire that is `IAC SB 42` plus that payload plus `IAC SE`.

Append that `{:subnegotiation, 42, payload}` to the `negotiate/2` return value on the callback that makes `:us` `{:yes, _}` while `request` is `:none`. `:him` may still be `:wantyes` or `:no`. Then set `request` to `:outstanding`. One such transition sends one `REQUEST`. The latch follows our direction only. It returns to `:none` when a `DONT` disables `:us`, or when a `{:timeout, 42}` clears a waiting `:us`. A peer `WONT` (the refusal of our `DO`, whether `:him` was `:wantyes` or `:yes`) and a timeout that leaves `:us` at `:yes` do not change it, so an outstanding `REQUEST` stays open and a later byte-identical `ACCEPTED` still agrees. The `DONT` core queues for that `WONT` is the `:him` reply, not a `:us` disable. A timeout callback itself sends nothing. After a real `:us` reset, a later new transition of `:us` into `:yes` sends a fresh `REQUEST`. Answering a peer `REQUEST` does not change the latch, so a peer exchange that happens while the latch is `:none` still leaves a later `:us` `:yes` transition free to send our one `REQUEST`.

Rejected: clearing the latch on peer `WONT` or on a `:him` timeout. RFC 2066 §2 ties our `REQUEST` to our `WILL` and the peer's `DO`. Their refusal of the other direction does not end that exchange. S2 keeps the `REQUEST` open across both.

A peer `REQUEST` is answered when `:him` is `{:yes, _}`, including when `:us` is not `:yes`. A peer `REQUEST` that arrives while `:him` is not `:yes` is consumed with `{:frames, [], state}` and no reply.

| Latch when the peer `REQUEST` arrives | Wire reply | Latch after | Session frame |
|---|---|---|---|
| `:outstanding` (our `REQUEST` is still open) | `REJECTED` (`<<3>>`) | stays `:outstanding` | none |
| `:none` or `:settled`, and some name matches the preferred list | `ACCEPTED` plus the peer's exact spelling of the first matching name | unchanged | one `:agreed` frame, canonical name |
| `:none` or `:settled`, and no name matches | `REJECTED` | unchanged | one `:rejected` frame |

"First matching name" follows the peer's list order, compared with `String.downcase/1`. RFC 2066 says that when both `REQUEST`s are in flight the server rejects the client's. S7's overlap cases that run while our `REQUEST` is open use that row. Cases that need a normal `ACCEPTED` either leave `:us` at `:wantyes` (no server `REQUEST`) or settle our `REQUEST` with an inbound `REJECTED` first. S12 settles with `REJECTED`, then sends the peer `REQUEST` and reads `ACCEPTED`.

Our own `REQUEST` does not include `[TTABLE ]`. The handler never sends `TTABLE-IS`.

`ACCEPTED` and `REJECTED` inbound are responses to our `REQUEST`. They are not the wire replies in the table above.

- While `request` is `:outstanding`, an `ACCEPTED` whose name is byte-identical to `"UTF-8"` or `"US-ASCII"` emits one `:agreed` frame with that canonical name and sets the latch to `:settled`.
- While `request` is `:outstanding`, a `REJECTED` (`<<3>>` and nothing after it) emits one `:rejected` frame and sets the latch to `:settled`.
- While `request` is `:none` or `:settled`, an inbound `ACCEPTED` or `REJECTED` returns `{:frames, [], state}`, sends nothing, and leaves the latch unchanged.
- Any other `ACCEPTED` while `:outstanding`, including `"utf-8"`, `"UTF8"`, or a name with a byte outside `0x21..0x7E`, is malformed: `{:frames, [], state}`, nothing sent, latch unchanged.

None of these send a second `REQUEST`.

Rejected: letting the peer send the only `REQUEST`. AC3 requires the handler to send one, with `UTF-8` first, once `:us` is `:yes`.

Rejected: waiting until `:him` is also `:yes` before our `REQUEST`. RFC 2066 §2 keys that send on our `WILL` and the peer's `DO`.

Rejected: holding a peer `REQUEST` until `:us` is `:yes`. RFC 2066 lets them send once they have sent `WILL` and received our `DO`, which is `:him` `:yes` alone. S7 covers that connection.

Rejected: answering a peer `REQUEST` with `ACCEPTED` while ours is outstanding. RFC 2066 requires the server to reject that simultaneous request, and our `REQUEST` stays the one the client must answer.

### Decision: translation tables are declined, and `[TTABLE]` is only a flag

On a peer `REQUEST` (command byte 1), look at the bytes immediately after the command before any separator or token check. If those bytes begin with nine bytes that `String.downcase/1` equals `"[ttable ]"`, consume that marker and the next single version byte. The version byte is ignored. A marker without a following version byte is malformed. The separator is the first byte after the version, and the charset list is parsed from there with the usual separator rules. The marker only means the peer would accept a translation table. This handler does not send one. It selects a supported name from the list that follows, the same way it selects from a `REQUEST` with no marker, and replies `ACCEPTED` or `REJECTED` from the peer-`REQUEST` table.

An example payload is `<<1, "[ttable ]", 1, 32, "UTF-8">>`. The reply is `ACCEPTED` plus the bytes `UTF-8`, and the frame name is `"UTF-8"`. A marker later in the payload, after a separator, is an ordinary token, not this flag.

`TTABLE-IS` (first byte 4) is answered with `TTABLE-REJECTED` (`<<5>>`). That reply is returned as a decode output. RFC 2066 §5 says `TTABLE-REJECTED` terminates the current CHARSET subnegotiation and leaves the character set unchanged. When `request` is `:outstanding`, set it to `:settled` and emit one `:rejected` frame (`name: nil`). A later `ACCEPTED` for that `REQUEST` is ignored: `{:frames, [], state}`, nothing sent, latch stays `:settled`. When `request` is `:none` or already `:settled`, still send `TTABLE-REJECTED`, emit no frame, and leave the latch unchanged, so a `REQUEST` that has not been sent can still go out on the next `:us` `:yes`.

`TTABLE-ACK` (6), `TTABLE-NAK` (7), and `TTABLE-REJECTED` (5), when they arrive from the peer, are unsolicited: no table exchange is in progress. Tolerate them with `{:frames, [], state}`, send nothing, emit no frame, and leave the latch unchanged.

Rejected: rejecting a peer `REQUEST` because it starts with `[TTABLE]`. The marker is willingness to receive a table, and the charset list after the version byte is still a normal `REQUEST`.

Rejected: replying `TTABLE-REJECTED` to `TTABLE-ACK`, `TTABLE-NAK`, or an inbound `TTABLE-REJECTED`. Those commands are not a table offer, and a reply would invent an exchange.

Rejected: leaving the latch `:outstanding` after our `TTABLE-REJECTED`. RFC 2066 §5 says that message ends the subnegotiation, so a later `ACCEPTED` must not agree it.

### Decision: the session frame distinguishes agreed, rejected, and unknown

`decode/2` emits a frame only when a CHARSET subnegotiation ends in agreement or in an explicit refusal of a charset list or of our outstanding `REQUEST`.

| Outcome | Frame |
|---|---|
| Agreement (inbound `ACCEPTED` byte-identical to `UTF-8` or `US-ASCII` while our `REQUEST` is outstanding, or our `ACCEPTED` of a peer name) | `{:charset, %{status: :agreed, name: name}}` |
| Inbound `REJECTED` of our outstanding `REQUEST`, our `TTABLE-REJECTED` of an inbound `TTABLE-IS` while our `REQUEST` is outstanding, or our `REJECTED` of a peer `REQUEST` that is not simultaneous | `{:charset, %{status: :rejected, name: nil}}` |
| Not yet agreed, option refused, malformed body, `ACCEPTED`/`REJECTED` while the latch is `:none` or `:settled`, a simultaneous peer `REQUEST`, `TTABLE-IS` while the latch is `:none` or `:settled`, or an unsolicited `TTABLE-ACK` / `TTABLE-NAK` / `TTABLE-REJECTED` | no frame |

`name` on an `:agreed` frame is the canonical binary `"UTF-8"` or `"US-ASCII"`. It is never `nil`, never `:rejected`, and never `:unknown`.

The session's current charset is the `name` of the latest `:agreed` frame, or unknown when no `:agreed` frame has arrived. A `:rejected` frame does not clear that name. Frames already delivered stay delivered. A `WONT` or a `DONT` publishes no frame by itself. A `WONT` leaves an outstanding `REQUEST` open. A `DONT` sets the latch to `:none`, so a later `ACCEPTED` for the cancelled `REQUEST` publishes nothing.

`decode/2` returns `{:frames, frames, state}` for every `{:subnegotiation, 42, _}`, including when `frames` is `[]`. `{:line, _}`, `{:command, _}`, and `{:subnegotiation, other, _}` return `{:pass, state}`.

Rejected: `{:charset, "UTF-8"}` with no status. A refusal would then have to reuse the same tuple or publish nothing, and a published `nil` would look like a charset name.

Rejected: emitting `%{status: :unknown, name: nil}` before agreement or on `WONT`. Unknown is the absence of an `:agreed` frame. Emitting it would be the same announcement as a refusal unless a third status existed, and AC5's refusal path publishes no charset name.

Rejected: putting the charset on `Connection.info/1`. That edits `apps/alchemy_core`.

### Decision: case-fold peer lists, and require exact bytes on inbound `ACCEPTED`

When choosing from a peer `REQUEST`, match a token to the preferred list with `String.downcase/1` on both sides. `"utf-8"` and `"UTF-8"` match `"UTF-8"`. `"us-ascii"` matches `"US-ASCII"`. `"utf8"`, `"UTF8"`, and `"ISO-8859-1"` do not match. The `:agreed` frame uses the canonical spelling. The `ACCEPTED` body we send uses the peer's token bytes unchanged.

An inbound `ACCEPTED` that answers our `REQUEST` must be byte-identical to one of the tokens we sent, `"UTF-8"` or `"US-ASCII"`. `"utf-8"` does not agree. S4 covers the two exact tokens. S7 covers case-folding on a peer `REQUEST`, including `"utf-8"`.

A token is one or more bytes in `0x21..0x7E`. After the optional `[TTABLE]` marker and version byte, `String.split(rest, <<sep>>, trim: true)` splits the list. The separator may be any byte in `0x20..0x7E`. A `0xFF` separator is malformed. Our own separator is space.

Rejected: case-folding an inbound `ACCEPTED`. RFC 2066 requires that name to be identical to a character set in the `REQUEST` we sent, and the bytes we sent are `"UTF-8"` and `"US-ASCII"`.

Rejected: exact byte match on a peer `REQUEST` list. RFC 2066 says case is not significant for names in the list, and S7 sends `utf-8`.

Rejected: an alias table (`utf8`, `cp65001`, a leading `x-`). The task has no registry beyond the two names this handler offers.

### Decision: do not unescape `IAC`

The parser has already turned `IAC IAC` into `0xFF` inside the payload. The handler treats `0xFF` as an illegal name byte. A payload that contains it, including `<<2, 255, "UTF-8">>`, is malformed: `{:frames, [], state}`, no wire reply, and the request latch unchanged. The handler does not scan for `IAC` and does not delete `0xFF`.

Outbound quoting happens once, inside `AlchemyCore.Telnet.Encoder.command/2`, for every subnegotiation this handler sends.

Rejected: unescaping again in the handler. That turns a quoted `0xFF` plus the following name bytes into a false `ACCEPTED "UTF-8"`.

### Decision: replies are decode outputs

*Amended after the merge-queue review of PR #68, with the user's approval.* This replaces the earlier "one serial replier per connection" decision. That decision sent replies from a separate process through `Connection.push/2`, so output from later events in the same inbound chunk could reach the wire before the reply. The merge queue rejected that ordering.

Core (T9) lets `decode/2` return `{:pass, frames, outs, state}`. The connection writes `outs` in order, before any frame reaches the session and before the next parser event. `:pass` does not claim the event, though, so later handlers would also see an answered option-42 body. This breaks option ownership (AC9, S9). T11 therefore adds one additive return to the core handler contract: `{:frames, frames, outs, state}`. It claims the event like `{:frames, frames, state}` and emits `outs` exactly like the `:pass` form, with earlier handlers' pass outs ahead of it. The change is the `decode` callback spec and docs in `apps/alchemy_core/lib/alchemy/protocol/handler.ex`, one clause in the private `decode/2` of `apps/alchemy_core/lib/alchemy_core/connection.ex`, and a core test in `apps/alchemy_core/test/handler_decode_pass_frames_test.exs`.

Every `{:subnegotiation, 42, payload}` is claimed. With a reply it returns `{:frames, frames, [{:subnegotiation, 42, reply}], state}`; without one, `{:frames, frames, state}`. `reply` is the body without `IAC SB 42` and `IAC SE` (`<<2, name::binary>>`, `<<3>>`, or `<<5>>`). Core encodes it once and quotes `0xFF`. There is no replier process, no `Connection.push/2` call, and no `encode/2` clause: `encode/2` returns `:pass` for everything. The handler does not define `output_transform/1`.

Replies leave in the order their events arrive, ahead of output from later events in the same chunk. S7 case 5 reads `ACCEPTED` then `REJECTED`. S7 case 6 (a peer `REQUEST` followed by `WONT` in one write) reads `ACCEPTED` and then `DONT`, in that order. The reply was chosen while `:him` was `:yes`, so the later `WONT` does not drop it.

The server's own `REQUEST` is still returned from `negotiate/2`.

Rejected: having the session return the reply message. `AlchemyCore.Session.Noop` and `AlchemyCore.TestSession` return no messages, so S7 and S12 would not put `ACCEPTED` on the wire.

Rejected: `GenServer.call` of `Connection.push/2` directly inside `decode/2`. The connection is the caller, and the call deadlocks.

### Decision: S12 uses a peer and a capturing session

S12 follows `AlchemyTelnet.TestPeer`. The helper sets `:plugins` to `[:alchemy_charset]` after applying overrides. The override list is this triple:

```elixir
[
  {:alchemy_core, AlchemyCore.TcpListener,
   [
     port: mud_port,
     connection: [
       protocol_handlers: [:charset],
       session: AlchemyCharset.TestCapture
     ]
   ]}
]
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
- `decode/2` and `encode/2` behave as in the frame, case, IAC, TTABLE, and decode-output decisions. A new `:agreed` frame stores that canonical name in `agreed`. A `:rejected` frame leaves `agreed` unchanged.

**Malformed bodies.** For `{:subnegotiation, 42, payload}`, return `{:frames, [], state}`, send nothing, and leave `request` unchanged when:

- `payload` is `<<>>`;
- the first byte is outside `1..7` (including a leading `0xFF`);
- the command is `REQUEST` (1), a leading `[TTABLE]` marker has no version byte, or there is no separator byte after the marker, or the separator byte is `0xFF`;
- the command is `ACCEPTED` (2) and the name is not byte-identical to `"UTF-8"` or `"US-ASCII"` (empty, `"utf-8"`, a truncated `"UT"`, or a byte outside `0x21..0x7E` all fail this way);
- the command is `ACCEPTED` or `REJECTED` and the latch is `:none` or `:settled`;
- any peer-list token contains a byte outside `0x21..0x7E`;
- the first byte is `TTABLE-ACK`, `TTABLE-NAK`, or `TTABLE-REJECTED`.

A well-formed peer `REQUEST` with no remaining tokens after the split is a refusal, not a malformed body: reply `REJECTED` when `:him` is `:yes`.

**Test support.**

- `AlchemyCharset.TestSibling` owns option 201, accepts `DO 201` with `WILL 201`, and returns `{:frames, [{:sibling_sb, bin}], opts}` for `{:subnegotiation, 201, bin}`. Any other subnegotiation is passed through and, when `notify` is set, reported as `{:sibling, :saw, event}` so S9 can see a leaked option-42 body.
- `AlchemyCharset.TestCapture` and `AlchemyCharset.TestPeer.with_live_peer/2` are as in the S12 decision. The peer copies the env of `:alchemy_core`, `:alchemy_runtime`, `:logger`, `:ecto`, `:ecto_sql`, `:postgrex`, and `:db_connection`.
- `apps/alchemy_charset/test/support/pipeline_driver.ex`, `test_session.ex`, and `line_handler.ex` are the A1 fallback only. Task 1 does not create them when `AlchemyCore.TestPipeline.open/2` runs.

### Invariants

- `apps/alchemy_core/**`, `apps/alchemy_telnet/**`, `config/**`, and `apps/alchemy_runtime/test/plugin_list_test.exs` are untouched. `mix.lock` changes only if Mix rewrites it. No new hex package is added.
- The compiled `:alchemy_core` and `:alchemy_telnet` application graphs do not reach `:alchemy_charset`.
- `options/0` is exactly `[42]`. The handler never answers, consumes, or rewrites an event for another option.
- Startup output is `IAC WILL 42` then `IAC DO 42`, and nothing else.
- A server `REQUEST` goes out only from `negotiate/2`, only on a transition that makes `:us` `{:yes, _}` while the latch is `:none`, and only once per such transition. `:him` is not part of that gate. `UTF-8` is first. The separator is space.
- A peer `REQUEST` is answered only when `:him` is `{:yes, _}`. `:us` is not part of that gate.
- An inbound `ACCEPTED` agrees only when the latch is `:outstanding` and the name is byte-identical to `"UTF-8"` or `"US-ASCII"`. Case-folding applies only to tokens in a peer `REQUEST`.
- An `:agreed` frame carries a canonical name. A `:rejected` frame carries `name: nil`. Unknown is no frame. A `:rejected` frame does not clear `agreed`.
- Inbound `ACCEPTED` or `REJECTED` while the latch is `:none` or `:settled` produces an empty frame list, no bytes, and an unchanged latch.
- The handler does not unescape `IAC`. It does not raise on a binary payload or an owned verb.
- The handler never sends `TTABLE-IS`. It answers `TTABLE-IS` with `TTABLE-REJECTED`. When that reply ends an outstanding server `REQUEST`, the latch becomes `:settled` and one `:rejected` frame is emitted. It sends nothing for inbound `TTABLE-ACK`, `TTABLE-NAK`, and `TTABLE-REJECTED`. It never defines `output_transform/1`.
- The request latch resets only when our `REQUEST` terminates (`ACCEPTED`, `REJECTED`, or our `TTABLE-REJECTED`) or when `:us` is disabled or times out. A peer `WONT` and a `:him` timeout leave an outstanding `REQUEST` open.
- Replies to peer subnegotiations are `decode/2` outputs, written in event order before output from later events in the same chunk. Every option-42 subnegotiation is claimed, so no other handler sees it.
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
**Files:** apps/alchemy_charset/mix.exs, apps/alchemy_charset/.formatter.exs, apps/alchemy_charset/test/test_helper.exs, apps/alchemy_charset/test/support/test_peer.ex, apps/alchemy_charset/test/support/fixtures.ex, apps/alchemy_charset/test/support/pipeline_driver.ex, apps/alchemy_charset/test/support/test_session.ex, apps/alchemy_charset/test/support/line_handler.ex, apps/alchemy_charset/test/charset_registration_test.exs, apps/alchemy_charset/test/charset_negotiation_test.exs, apps/alchemy_charset/test/charset_request_test.exs, apps/alchemy_charset/test/charset_accepted_test.exs, apps/alchemy_charset/test/charset_rejected_test.exs, apps/alchemy_charset/test/charset_ttable_test.exs, apps/alchemy_charset/test/charset_peer_request_test.exs, apps/alchemy_charset/test/charset_malformed_test.exs, apps/alchemy_charset/test/charset_coexistence_test.exs, apps/alchemy_charset/test/charset_core_regression_test.exs, apps/alchemy_charset/test/charset_documentation_test.exs, apps/alchemy_charset/test/charset_live_boot_test.exs, mix.lock
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12

Create the app skeleton under "Package and interfaces": `mix.exs`, `.formatter.exs` (`import_deps: [:alchemy_core]`), and `test_helper.exs`. Add no modules under `lib/`. Tests reach `AlchemyCharset.Manifest` and `AlchemyCharset.Handler` through `Module.concat` and `apply/3`, so `MIX_ENV=test mix compile --warnings-as-errors` passes while every new test fails at runtime.

`test/support/fixtures.ex` holds `AlchemyCharset.TestSibling` and `AlchemyCharset.TestCapture`. `test/support/test_peer.ex` holds `AlchemyCharset.TestPeer.with_live_peer/2`. Create `test/support/pipeline_driver.ex`, `test/support/test_session.ex`, and `test/support/line_handler.ex` only if A1 fails, as that assumption describes.

Pipeline tests use `AlchemyCore.TestPipeline.open(:test_transport, ...)` and `session: {AlchemyCore.TestSession, notify: self()}`. Handlers are `[{handler, notify: self()}]` unless a scenario says otherwise. `handler` is `Module.concat([AlchemyCharset, Handler])`.

Every connection's first output is two recvs: `<<255, 251, 42>>` (`IAC WILL 42`) and then `<<255, 253, 42>>` (`IAC DO 42`). Drain both before other assertions. Silence is `assert {:timeout, _} = catch_exit(TestPipeline.recv(wire, 200))`. The `REQUEST` binary is `<<255, 250, 42, 1, 32, "UTF-8", 32, "US-ASCII", 255, 240>>`. Our direction is enabled by sending `IAC DO 42` (`<<255, 253, 42>>`); the `REQUEST` is the next server bytes after that, and `:him` may still be `:wantyes`. The peer's direction is enabled by sending `IAC WILL 42` (`<<255, 251, 42>>`), which does not itself produce a `REQUEST`.

`charset_documentation_test.exs` is `@moduletag :docs`.

| Id | Assertions |
|---|---|
| S1 | `manifest/0` has `id: :charset`, `version: "0.1.0"`, `requires: []`, and `contract_version == Alchemy.Plugin.contract_version()`. `PluginLoader.load([:alchemy_charset])` returns `{:ok, snap}` with one registration: `type: :protocol_handlers`, `key: :charset`, `owner: :charset`, `module` the handler, and `options/0 == [42]`. Walk the compiled `.app` graphs of `:alchemy_core` and `:alchemy_telnet` the way `dependency_graph_test.exs` walks `applications`, `included_applications`, and `optional_applications`, and assert `:alchemy_charset` is in neither. |
| S2 | Case A: drain `WILL`/`DO`, send `IAC DO 42`, recv exactly the `REQUEST` binary, notify `%{us: {:yes, :empty}, him: {:wantyes, :empty}}`, and `Connection.info(conn).options[42].local == :yes`. Then send `IAC WILL 42`, assert 200 ms of silence, notify both sides `{:yes, :empty}`, and `options[42].remote == :yes`. A second `DO` and a second `WILL` are silent and produce no notify and no second `REQUEST`. Case B, fresh connection: after the offer, send `IAC DONT 42` and `IAC WONT 42`. Both are silent, both sides notify `{:no, :empty}`, `local` and `remote` are `:no`, and no `REQUEST` is received. Two further `DONT`/`WONT` pairs are silent. Send `IAC SB 42 ACCEPTED "UTF-8" IAC SE` and `refute_receive` a `{:charset, _}` frame. Then send `IAC DO 42` and recv `IAC WILL 42` (`<<255, 251, 42>>`) and then the `REQUEST` as two recvs. Then send `IAC WILL 42` and recv exactly one `IAC DO 42`, with no second `REQUEST`. Case C: drain the offer, send `IAC DO 42`, recv the `REQUEST`, local `:yes`, him still `{:wantyes, :empty}`. Then send `IAC WONT 42`, silence, remote `:no`, no frame from the `WONT`, and no second `REQUEST` within 200 ms. Then send `ACCEPTED "UTF-8"` and assert one `:agreed` frame named `"UTF-8"`. The latch stayed `:outstanding`. Fresh connection: send only `IAC WONT 42`, silence, remote `:no`, and a 200 ms recv shows no `REQUEST`. Case D: enable our direction through the `REQUEST`, send `IAC WILL 42` (silence, remote `:yes`), then send `IAC WONT 42` and recv exactly one `IAC DONT 42` (`<<255, 254, 42>>`), remote `:no`, notify him `{:no, :empty}`, and `refute_receive` a `{:charset, _}` from the `WONT`. A following `ACCEPTED "UTF-8"` yields one `:agreed` frame named `"UTF-8"` and no second `REQUEST`. Case E, fresh connection opened with `negotiation_timeout_ms: 400` and `notify: self()`: drain the offer and send `IAC DO 42` immediately, then recv the `REQUEST` before the timer. `assert_receive` `{:alchemy_charset, :negotiated, {:timeout, 42}, %{us: {:yes, :empty}, him: {:no, :empty}}}` within 1_000 ms. `options[42].local` stays `:yes` and `remote` is `:no`. Send `ACCEPTED "UTF-8"` and assert one `:agreed` frame named `"UTF-8"`. No second `REQUEST`. |
| S3 | Drain the offer and send `IAC DO 42`. The next recv equals the `REQUEST` binary. Decode that binary enough to assert command byte `1`, separator `32`, and the list `["UTF-8", "US-ASCII"]` in that order. A following `IAC WILL 42` is silent for 200 ms (no second `REQUEST`). `:him` is not required for this recv. |
| S4 | On one connection, send `IAC DO 42` and recv the `REQUEST`, then send `IAC SB 42 <<2, "UTF-8">> IAC SE`. Assert exactly one `{:session_frame, conn, {:charset, %{status: :agreed, name: "UTF-8"}}}` and `refute_receive` a second `{:charset, _}`. On a second connection, `ACCEPTED "US-ASCII"` yields `name: "US-ASCII"`. There is no `"utf-8"` success on this path. Also call `decode/2` directly, after `init/1` and `negotiate({:do, 42}, state)`, with `{:subnegotiation, 42, <<2, "UTF-8">>}` and assert that same `:agreed` frame. |
| S5 | Handlers are the charset handler, then `{AlchemyCore.TestProtocol.Line, notify: self()}`. Send `IAC DO 42` and recv the `REQUEST`. Send `IAC SB 42 <<3>> IAC SE`. Assert exactly one `{:charset, %{status: :rejected, name: nil}}`. `refute_receive` a frame whose `status` is `:agreed` or whose `name` is a binary. A 200 ms recv times out. Then send another `REJECTED` and an `ACCEPTED "UTF-8"`. Each returns no frame and no bytes, and the latch stays `:settled` (no second `REQUEST`). Send `"ping\r\n"` and assert `{:test_line, "ping"}`. |
| S6 | Send `IAC DO 42` so the `REQUEST` is outstanding, then send `IAC WILL 42` so `:him` is `:yes`. (1) `TTABLE-IS` (`<<4, 1>>`) replies with `<<255, 250, 42, 5, 255, 240>>`, emits one `{:charset, %{status: :rejected, name: nil}}`, sets the latch to `:settled`, and a following `ACCEPTED "UTF-8"` yields no frame and no bytes. (2) On a fresh connection, brought to the same point, `TTABLE-ACK` (`<<6>>`) sends nothing, emits no frame, and leaves the latch `:outstanding`; a following `ACCEPTED "UTF-8"` still agrees. (3) The same for `TTABLE-NAK` (`<<7>>`). (4) The same for inbound `TTABLE-REJECTED` (`<<5>>`). Each of (2)–(4) stays open, and a later `"ping\r\n"` with the Line handler yields `{:test_line, "ping"}`. (5) On a fresh connection, send `DO` and recv the `REQUEST`, send `WILL`, then settle with inbound `REJECTED`. Send a peer `REQUEST` whose payload is `<<1, "[ttable ]", 1, 32, "UTF-8">>`. Assert wire `ACCEPTED` plus the bytes `UTF-8` (`<<255, 250, 42, 2, "UTF-8", 255, 240>>`) and one `:agreed` frame named `"UTF-8"`. No `TTABLE-IS` is sent. |
| S7 | (1) Only the peer's direction: drain the offer, send `IAC WILL 42`, assert 200 ms with no `REQUEST`, notify `%{us: {:wantyes, :empty}, him: {:yes, :empty}}`. Send payload `<<1, 32, "utf-8">>`. Recv `<<255, 250, 42, 2, "utf-8", 255, 240>>` and one `:agreed` frame named `"UTF-8"`. `:us` is still not `:yes`. (2) Both directions, our `REQUEST` settled: send `DO`, recv the `REQUEST`, send `WILL` (silence), send inbound `REJECTED`, assert the `:rejected` frame. Then payload `<<1, 32, "KOI8-R", 32, "us-ascii">>` replies `ACCEPTED` plus the bytes `us-ascii`, and the frame name is `"US-ASCII"`. (3) Same setup as (2): payload `<<1, 32, "KOI8-R">>` replies `REJECTED` and one `:rejected` frame, and `refute_receive` an `:agreed` frame. (4) Simultaneous: send `DO`, recv the `REQUEST`, send `WILL`, do not answer our `REQUEST`. Send peer `REQUEST` `<<1, 32, "UTF-8">>`, recv `REJECTED`, `refute_receive` any `{:charset, _}`, then send `ACCEPTED "UTF-8"` and assert the `:agreed` frame named `"UTF-8"`. (5) Reply order, only `:him` enabled as in (1): one `send_bytes` of SB `REQUEST` `<<1, 32, "utf-8">>` immediately followed by SB `REQUEST` `<<1, 32, "KOI8-R">>`. Assert the `:agreed` frame named `"UTF-8"` and then the `:rejected` frame. Recv `ACCEPTED` plus `utf-8`, then `REJECTED`, in that order. (6) Same-chunk disable, only `:him` enabled as in (1): one `send_bytes` of SB `REQUEST` `<<1, 32, "utf-8">>` immediately followed by `IAC WONT 42`. Assert one `:agreed` frame named `"UTF-8"`. Read until both `<<255, 250, 42, 2, "utf-8", 255, 240>>` and `<<255, 254, 42>>` (`IAC DONT 42`) have arrived, in that order (amended: replies are decode outputs). |
| S8 | Handlers are the charset handler, then `AlchemyCore.TestProtocol.Line`. Send `IAC DO 42` and recv the `REQUEST`. Send each of these as its own SB and assert no `{:charset, _}` and no crash: empty (`IAC SB 42 IAC SE`); `ACCEPTED "UT"`; `ACCEPTED "utf-8"`; `REQUEST` with no separator (`<<1>>`); separator `0xFF` (`<<1, 255, "UTF-8">>`); unknown command `<<9>>`; wire `IAC SB 42 ACCEPTED IAC IAC "UTF-8" IAC SE`, which the parser delivers as `<<2, 255, "UTF-8">>`. Also call `decode/2` directly with that already-unescaped payload and assert `{:frames, [], _}`. The latch is still `:outstanding`. Then send `ACCEPTED "UTF-8"` and `"ping\r\n"`. Assert the `:agreed` frame named `"UTF-8"` and `{:test_line, "ping"}`. |
| S9 | `PluginLoader.load([:alchemy_charset, :alchemy_telnet])` returns two `:protocol_handlers` registrations, keys `:charset` and `:telnet_baseline`, whose `options/0` lists are disjoint. Pipeline handlers, charset first: charset, `AlchemyTelnet.Handler`, and `AlchemyCharset.TestSibling`, each with `notify: self()`. Drain only `WILL 42` and `DO 42`. Send `IAC DO 0` → `IAC WILL 0`; `IAC DO 3` → `IAC WILL 3`; `IAC DO 6` → recv `<<255, 251, 6>>` and then `<<255, 252, 6>>` as two recvs (the queue holds `WONT` until `WILL` is acknowledged); `IAC DO 201` → `IAC WILL 201` and `{:sibling, :negotiated, {:do, 201}}`. After those four exchanges, `refute_receive {:alchemy_charset, _, _, _}`. Send `IAC DO 42` and recv the `REQUEST`; charset notify shows `:us` `{:yes, :empty}` and `:him` still `{:wantyes, :empty}`. Send `IAC WILL 42` and assert silence. Send `IAC SB 201 "a" IAC IAC "b" IAC SE` and assert `{:sibling_sb, <<"a", 255, "b">>}` plus no further charset notify. Send `ACCEPTED "UTF-8"`, assert the `:agreed` frame, and `refute_receive {:sibling, :saw, {:subnegotiation, 42, _}}`. Then (amended) send a peer `REQUEST` and a `TTABLE-IS`, assert each reply on the wire, and refute sibling sight of option 42 after each. |
| S10 | `async: true`. Handlers: charset, telnet, `AlchemyCore.TestProtocol.Line`, `AlchemyCharset.TestSibling`, each notified. (a) Drain `WILL 42` and `DO 42` on a split connection and a control connection. Write `IAC DO 0` plus `IAC SB 201 "a" IAC IAC "b" IAC SE` one byte at a time versus one write. Both reply `IAC WILL 0` and both deliver `{:sibling_sb, <<"a", 255, "b">>}`. Then send `IAC DO 42`, recv the `REQUEST`, and write `ACCEPTED "UTF-8"` one byte at a time versus one write; both deliver `{:charset, %{status: :agreed, name: "UTF-8"}}`. (b) Write `<<"x", 255, 255, "y\r\n">>` and assert `{:test_line, <<"x", 255, "y">>}`. (c) `max_frame_bytes: 1_024`, `oversize_policy: :truncate`. Option 201 body `:binary.copy("B", 4_096)` yields one `{:sibling_sb, :binary.copy("B", 1_024)}`, and a later line still arrives. Option 42 body `<<2>> <> :binary.copy("A", 4_095)` is 4 096 bytes and is truncated to the 1 024-byte prefix `<<2>> <> :binary.copy("A", 1_023)`. That prefix is `ACCEPTED` plus a run of `A` bytes, which is not the token `"UTF-8"` or `"US-ASCII"`, so there is no `{:charset, _}` frame, and a later line still arrives. (d) Send `IAC DO 99` three times and receive `IAC WONT 99` each time. Send `IAC WILL 99` three times and receive `IAC DONT 99` each time. Send `IAC DONT 99` and `IAC WONT 99` and assert silence. No `{:alchemy_charset, _, _, _}` and no `{:alchemy_telnet, _, _, _}` for option 99. |
| S11 | `@moduletag :docs`. Do not edit `plugin_list_test.exs`. From `Path.expand("../../..", __DIR__)`, read `config/config.exs` and `config/runtime.exs` and assert neither contains `alchemy_charset`. Assert `config/config.exs` contains `protocol_handlers: [:telnet_baseline]` (main's default since T57, PR #78) and does not contain `:charset`. Assert `Application.fetch_env(:alchemy_runtime, :plugins) == {:ok, []}`. Read `README.md` from that same root, split on the heading `### CHARSET (option 42)`, and assert the section after it contains `:alchemy_charset`, `:charset`, `protocol_handlers`, `:telnet_baseline`, and `:alchemy_telnet`. |
| S12 | `async: false`. Read `mud_port`, assert it equals `String.to_integer(System.fetch_env!("MUD_PORT"))`, listen and close it to prove it is free. `with_live_peer` takes the triple in the S12 decision. Assert `ensure_all_started` returned `{:ok, _}`. Start `AlchemyCharset.TestCapture` inside the peer, then `:gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)`. Read until the buffer contains `<<255, 251, 42>>` and then `<<255, 253, 42>>` (two writes; do not assume one recv). Send `<<255, 253, 42>>` and `<<255, 251, 42>>`. The `REQUEST` is produced by their `DO`. Read until that `REQUEST` binary is present, and do not require a second `REQUEST` after their `WILL`. Send `IAC SB 42 <<3>> IAC SE`, then send `IAC SB 42 <<1, 32, "UTF-8">> IAC SE`. Read until `<<255, 250, 42, 2, "UTF-8", 255, 240>>` is present. Poll `:peer.call` on `frames/0` for up to one second and assert the frames include `{:charset, %{status: :agreed, name: "UTF-8"}}`. |

Finish with `MIX_ENV=test mix compile --warnings-as-errors` passing, then the A1 command `set -a; . ./.env.worktree; set +a; mix test apps/alchemy_charset/test/charset_negotiation_test.exs`. That test must reach `AlchemyCore.TestPipeline.open/2` and fail because the handler is missing. Every new test fails. Commit `mix.lock` only if Mix changed it. Do not edit `apps/alchemy_core`, `apps/alchemy_telnet`, `config`, or `apps/alchemy_runtime/test/plugin_list_test.exs`. Do not add `pipeline_driver.ex`, `test_session.ex`, or `line_handler.ex` unless that targeted run cannot see `AlchemyCore.TestPipeline`, `AlchemyCore.TestSession`, and `AlchemyCore.TestProtocol.Line`.

### Task 2. Implement the CHARSET manifest and handler
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_charset/lib/alchemy_charset/manifest.ex, apps/alchemy_charset/lib/alchemy_charset/handler.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S12

Implement `AlchemyCharset.Manifest` and `AlchemyCharset.Handler` as specified under "Package and interfaces" and the decisions above. Build the server `REQUEST` in `negotiate/2` when `:us` becomes `:yes` and the latch is `:none`. Answer a peer `REQUEST` when `:him` is `:yes`, even if `:us` is not. Return replies as `decode/2` outputs with `{:frames, frames, outs, state}` (amended; see "Decision: replies are decode outputs"). `encode/2` returns `:pass`. A peer `WONT` or a `:him` timeout does not clear an outstanding server `REQUEST`. An inbound `TTABLE-IS` while that `REQUEST` is outstanding is answered with `TTABLE-REJECTED`, sets the latch to `:settled`, and emits one `:rejected` frame. Do not unescape `IAC`. Case-fold with `String.downcase/1` only when selecting from a peer list. Compare an inbound `ACCEPTED` to `"UTF-8"` and `"US-ASCII"` with byte equality.

Change nothing under `apps/alchemy_core` (except the amended decode return), `apps/alchemy_telnet`, `config`, or `apps/alchemy_runtime`. Do not edit Task 1 tests. A failing assertion is a handler bug.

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
- the startup `IAC WILL 42` then `IAC DO 42`; the server sends one `REQUEST` (`UTF-8`, then `US-ASCII`, space separator) when the peer answers with `DO` (`:us` `:yes`), without waiting for `WILL`; a `DONT`, or a `WONT` that arrives before that `DO`, sends no `REQUEST`; a `WONT` after the `REQUEST` does not cancel it; a repeated positive verb is silent;
- a peer `REQUEST` is answered when the peer has sent `WILL` (`:him` `:yes`), even if `:us` is not `:yes`; a simultaneous peer `REQUEST` while ours is outstanding is `REJECTED`;
- the session frames `{:charset, %{status: :agreed, name: name}}` and `{:charset, %{status: :rejected, name: nil}}`, with unknown meaning no `:agreed` frame has arrived, and a `:rejected` frame leaving the last agreed name in place;
- case-folding only when choosing from a peer list, an `ACCEPTED` reply that keeps the peer's spelling, and an inbound `ACCEPTED` that must repeat `"UTF-8"` or `"US-ASCII"` byte for byte;
- a `[TTABLE]` marker at the start of a peer `REQUEST` is a willingness flag and the charset after the version byte is selected normally; `TTABLE-IS` is answered with `TTABLE-REJECTED`, and when our `REQUEST` is outstanding that reply ends it with a `:rejected` frame so a later `ACCEPTED` is ignored; inbound `TTABLE-ACK`, `TTABLE-NAK`, and `TTABLE-REJECTED` get no reply; session text is not translated;
- malformed CHARSET bodies, and an `ACCEPTED` or `REJECTED` that arrives when no server `REQUEST` is outstanding, produce no frame and leave the connection up;
- `notify: pid` and the message `{:alchemy_charset, :negotiated, event, %{us: state, him: state}}`;
- that the plugin calls `AlchemyTelnet.QMethod` and does not change core parsing. Core already unescapes `IAC IAC` before the handler sees a payload.

Do not touch code or tests.

Run `set -a; . ./.env.worktree; set +a; mix test` so S11 runs with the rest of the suite.

## Risks

- **README collisions.** T9, T10, T12, and T16 add their own subsections. Task 3 only appends a headed block at the end of `README.md`. A merge that also appends keeps both blocks. S11 looks for `### CHARSET (option 42)` and does not care about order.
- **Reply path.** Sending `ACCEPTED` by returning a frame, or by calling `Connection.push/2` on the connection process, drops the reply or deadlocks. Replies go out as `decode/2` outputs. The server `REQUEST` stays on the `negotiate/2` return path.
- **Reply order against other output in the same chunk.** Amended: the earlier replier left this order unguaranteed, and the merge queue rejected it. Replies are now decode outputs, so they leave ahead of output from later events in the same chunk. S7 case 6 asserts `ACCEPTED` before `DONT`.
- **Core contract edit.** The additive `{:frames, frames, outs, state}` return touches `apps/alchemy_core` next to T12's edits. Existing handlers are unaffected because no current return shape changes.
- **Escaping the payload twice.** Core already removes `IAC IAC`. A second unescape turns S8's `<<2, 255, "UTF-8">>` into `ACCEPTED "UTF-8"` and publishes a false agreement. Outbound bytes go through `Encoder.command/2` once.
- **`{:frames, ...}` (three- or four-tuple) still consumes.** That is what keeps option 42 away from the sibling. Using it for a line or for option 201 would swallow S5's line and S9's sibling SB.
- **`WILL` and `DO` on every connect.** Both offers are unconditional, including for TCP clients that never negotiate. The offer timer is the existing `negotiation_timeout_ms`, and `{:timeout, 42}` clears both waiting Q-method sides. The request latch resets on that event only when `:us` was waiting. A `:him` timeout leaves an outstanding `REQUEST` open. A deployment that wants CHARSET registered but silent would need a later `:offer` opt this task does not add.
- **Simultaneous `REQUEST`.** S7 case 4 and S12 settle or reject in the RFC 2066 server direction. Accepting the peer list while our `REQUEST` is outstanding makes case 4 fail and can leave two subnegotiations active.
- **Assumption A1 fails.** If core test support is missing from the charset test path, Task 1 adds `apps/alchemy_charset/test/support/pipeline_driver.ex`, `test_session.ex`, and `line_handler.ex` and points the pipeline tests at them. It does not edit the other apps.
- **Port contention (A2).** S12 binds `MUD_PORT`, as do core's listener boot and the Telnet live boot. The precheck makes a collision fail immediately. The test must keep reading the port from the environment.

## Unresolved

None. The offer is `WILL` then `DO`. Our `REQUEST` waits only for `:us` `:yes`, and only a `:us` disable or timeout cancels it. A peer `REQUEST` is answered when `:him` is `:yes`, and that reply is sent even if `:him` drops later in the same chunk. Agreed and rejected are different frames, unknown is no frame, peer lists case-fold onto `UTF-8` and `US-ASCII`, an inbound `ACCEPTED` must repeat those tokens byte for byte, our `TTABLE-REJECTED` settles an outstanding `REQUEST`, and the handler does not unescape `IAC`.
