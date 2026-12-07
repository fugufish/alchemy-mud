# Plan: Protocol plugin: MTTS
**Status:** Draft
**Task:** T9 Protocol plugin: MTTS (#9)
**PRD:** GitHub issue #9@b44981a

## Global constraints

Source of truth: `qa-plan.md`, Approved at `d6d09b1`. The user approved AC1–AC13 and S1–S14. Every scenario is automated, and none is user-facing. There is no PRD, architecture or UX document. No seed data, sign-off accounts, flags or `.maestro/signoff/*.local.json` are needed.

**Scope.** Add a new umbrella app, `apps/alchemy_mtts`. It is a T2 plugin that registers one `:protocol_handlers` handler owning option 24 (TTYPE, RFC 1091). The handler offers `DO 24`, and once the peer agrees it runs the MTTS `SEND`/`IS` cycle. It reports the client name, terminal type and MTTS capability flags to the session as one `{:mtts, result}` frame. It reuses `AlchemyTelnet.QMethod` for option-24 negotiation state.

Out of scope:
- any change under `apps/alchemy_core/**` or `apps/alchemy_telnet/**`, including their `test/support`;
- any change to `config/**`, the root `mix.exs` or the releases. The plugin is **not** enabled by default;
- what a game session does with the `{:mtts, result}` frame;
- wrap-around detection (a client that answers with an earlier value instead of repeating the last one). This is a QA-plan scope limit; such a client stops at the bound;
- the sibling NAWS (T10), ECHO (T12) and EOR (T16) plugins. Their sessions each add their own README subsection in parallel.

### Verified project facts

Checked on this worktree at `d6d09b1`. These describe the current code; they are not proposals.

- **Handler callbacks.** `Alchemy.Protocol.Handler` (`apps/alchemy_core/lib/alchemy/protocol/handler.ex`) has `options/0`, `init/1`, `negotiate/2`, `decode/2`, `encode/2` and the optional `output_transform/1`. Only `init/1` and `negotiate/2` can return wire output (`negotiation_out()`, which includes `{:subnegotiation, opt, iodata}`). `decode/2` returns only `{:frames, frames, state} | {:pass, state}`: **it cannot send bytes**. `encode/2` returns bytes, but only for a message pushed through `AlchemyCore.Connection.push/2` or returned by the session.
- **No handler tick.** The handler receives no timer or tick of its own:
  - `negotiate/2` gets `{:timeout, opt}` only from core's negotiation timer, which `Negotiation.emit_one/2` arms only when a positive verb moves a side from `:no` to `:wantyes`. Once option 24's remote side is `:yes`, nothing re-arms it.
  - The idle timer (`{:alchemy_idle_timeout, token}`) stops the connection with `:normal`. No handler callback runs; only the session's optional `terminate/2` does.
  - `Connection.handle_info/2` drops every other message (`def handle_info(_message, state)`), so `Process.send_after(self(), …)` from inside a handler callback is silently discarded.
  - Inbound transport events are matched on the handle's private `ref`, which handlers never see.
- **Session frames come only from `decode/2`.** `handle_frames/2` is reached only from `run_event/2` for line, subnegotiation and command events. A frame therefore needs an inbound event that reaches this handler's `decode/2`.
- **`decode/2` order.** Core calls `decode/2` on every handler in configured order and stops at the first `{:frames, …}`. If all pass, a line becomes `[{:line, line}]` and every other event becomes `[]`. `TcpListener.prepare_connection/1` puts resolved `protocol_handlers` **before** `connection: [handlers: …]`.
- **Negotiation for option 24.** `init/1` output `{:do, 24}` makes core's remote side `:wantyes` and arms the negotiation timer. Core then handles the reply:

  | Inbound | Remote side | Core action |
  |---|---|---|
  | `WILL 24` | `:wantyes` | cancels the timer, sets `:yes`, calls `negotiate({:will, 24})` |
  | `WILL 24` | `:yes` | returns `[]` **without calling the handler** |
  | `WILL 24` | `:no` | sets `:requested`, calls the handler, and refuses unless the handler emits `{:do, 24}` |
  | `WONT 24` | `:wantyes` | sets `:no` and calls the handler; nothing is sent |

  A positive verb on a `:yes`/`:wantyes` side is suppressed in `emit_one/2`.
- **Subnegotiation wire format.** `Encoder.command(:subnegotiation, {24, <<1>>})` is public and produces `IAC SB 24 01 IAC SE`, doubling any `0xFF`. The parser un-doubles `IAC IAC` inside SB. It caps the SB buffer at `max_frame_bytes`; under `:truncate` it emits the truncated body.
- **`AlchemyTelnet.QMethod`** (`apps/alchemy_telnet/lib/alchemy_telnet/q_method.ex`) is pure and option-agnostic. It provides `new/0`, `state/3`, `request/4`, `inbound/3` and `timeout/3`. `request(q, :him, 24, :enable)` gives `{:wantyes, :empty}` and `[{:do, 24}]`. `inbound` of `{:will, 24}` from `:wantyes` gives `{:yes, :empty}` and `[]`. From `:no` with `accept? = true`, it gives `{:yes, :empty}` and `[{:do, 24}]`.
- **Depending on `:alchemy_telnet` is sound.**
  - `PluginLoader.load/1` only calls `Application.load/1` on the configured apps and reads plugin requirements from `Manifest.requires`, not from `.app` `:applications`. Its moduledoc states it never calls `ensure_all_started`.
  - `alchemy_telnet` has no `mod:` and starts no processes.
  - A Mix dependency on `{:alchemy_telnet, in_umbrella: true}` therefore puts `AlchemyTelnet.QMethod` on the code path (and in any release that includes `:alchemy_mtts`). It does **not** register `:telnet_baseline` or require `:alchemy_telnet` in `:alchemy_runtime, :plugins`.
  - `runtime: false` would be wrong, because `QMethod` is called at runtime.
- **Live boot helper.** `AlchemyTelnet.TestPeer.with_live_peer/2` hard-codes `:plugins` to `[:alchemy_telnet]`, so this task needs its own helper. In `:test`, `config/runtime.exs` sets the listener to `port: 0` and `:alchemy_core, :mud_port` from `MUD_PORT`, which is required and comes from `.env.worktree`.
- **Test support.** `AlchemyCore.TestPipeline` (defaults: `idle_timeout_ms: 10_000`, `negotiation_timeout_ms: 5_000`, `max_frame_bytes: 1_024`, `:truncate`), `AlchemyCore.TestSession` (sends `{:session_frame, conn, frame}`) and `AlchemyCore.TestTransport` are compiled for `MIX_ENV=test`. `apps/alchemy_telnet` tests already use them through an `in_umbrella` dependency on `alchemy_core` (T6 assumption A1, now proven).
- **Plugin config.** `config :alchemy_runtime, :plugins, []` is committed, and `apps/alchemy_runtime/test/plugin_list_test.exs` asserts it. `AlchemyCore.DependencyGraphTest` does not forbid `:alchemy_mtts`, so S1 checks the core closure on the plugin side, as T6 did.
- **README.** It has `## Telnet socket server` → `### Baseline Telnet options` (line 155), followed by `## Plugins` (line 221).

### Assumptions to verify (Task 1)

- **A1.** `{:alchemy_telnet, in_umbrella: true}` compiles cleanly next to `{:alchemy_core, in_umbrella: true}`, and `alchemy_telnet`'s `test/support` modules do not clash with this app's. Every new test module uses the `AlchemyMtts.` prefix. Prove it with `MIX_ENV=test mix compile --warnings-as-errors`.
- **A2.** Calling `AlchemyCore.Connection.push/2` from a short-lived process started inside a handler callback reaches this handler's `encode/2` within one connection mailbox turn, under both `TestTransport` and ThousandIsland. S5 and S14 exercise it.
- **A3.** Umbrella `mix test` runs one app at a time, so S14 never binds `MUD_PORT` at the same time as T3's S2 or T6's S8. S14 still prechecks that the port is free and fails with a clear message if it is not.

### Decision: `SEND` starts on the Q-method transition to `:yes`, not on the raw `WILL`

In `negotiate/2` the handler records `before = QMethod.state(q, :him, 24)` and applies the event through `QMethod`. It emits `{:subnegotiation, 24, <<1>>}` (`SEND`) only when all of these hold:
- the remote side moved from something other than `:yes` to `{:yes, _}` in this call;
- the cycle phase is `:probing`, so no cycle has started or closed.

`negotiate/2` returns that `SEND` as ordinary negotiation output. Core therefore enqueues it in the same position as any reply: after the frames and replies of every earlier event (AC3).

- On the normal and crossed paths (`:wantyes` → `:yes`), `QMethod` returns `[]`, so `SEND` is the only output.
- On the `:no` path (the peer asks after our offer timed out), `QMethod` returns `[{:do, 24}]`. The cycle is already closed by then (see the AC8 decision), so no `SEND` follows. This is the AC7 "never retries" rule.
- A duplicate `WILL 24` never reaches the handler, because core swallows it on a `:yes` side. So `SEND` cannot be sent twice.

Rejected: triggering on `{:will, 24}` itself. On the `:no` path, and if core ever delivers a confirming verb, this would send `SEND` without the side being settled, or twice. QA risk "Q-method interplay" names this exactly.

Rejected: an ad hoc local `:wantyes`/`:yes` table. AC12 requires `AlchemyTelnet.QMethod`, and the QA plan forbids forking it.

### Decision: later `SEND`s go out through `Connection.push/2` → the handler's own `encode/2`

`decode/2` cannot return wire output, but each `IS` that does not end the cycle must draw another `SEND` (AC4). When `decode/2` accepts such an `IS`, it does the following:
1. increments `sends`;
2. sets the quiet deadline;
3. calls `Task.start(fn -> AlchemyCore.Connection.push(conn, {:alchemy_mtts, :send, sends}) end)`, where `conn = self()`.

The connection runs `encode/2` on every handler in order. Every other handler passes unknown terms; T6's baseline handler and every core fixture return `:pass`. `AlchemyMtts.Handler.encode({:alchemy_mtts, :send, n}, state)` behaves like this:
- it returns `{:ok, Encoder.command(:subnegotiation, {24, <<1>>}), state}` when `phase == :awaiting` and `n == state.sends`;
- otherwise (stale, or the cycle closed meanwhile) it returns `{:ok, [], state}`. Core then enqueues nothing, because `OutputQueue.push/2` skips zero-length writes;
- it never returns `:pass` for its own tag, so core never logs "dropping output".

Every other message returns `:pass`. `push/2` catches exits, so a connection that has closed returns `{:error, :closed}` and the task simply ends.

Ordering consequence: a follow-up `SEND` is enqueued after everything produced by the inbound chunk that carried the `IS`. The QA plan pins exact ordering only for the first `SEND` (AC3), which goes through `negotiate/2`.

Rejected: `send(self(), …)` or `Process.send_after(self(), …)` from the callback. `Connection.handle_info/2` drops unknown messages.

Rejected: a core change that lets `decode/2` return negotiation output, or adds a handler `handle_info`. Both change the frozen T3 contract, which the brief rules out.

Rejected: asking the session to emit the `SEND`. It makes every game session aware of MTTS internals.

### Decision: the `SEND` bound is 4

`@max_sends 4` is a module constant, exposed as `AlchemyMtts.Handler.max_sends/0` for tests and not configurable. The `WILL`-triggered `SEND` counts as the first. After the `IS` that answers the 4th `SEND`, the handler closes the cycle and sends no 5th, whether or not that `IS` repeated.

Justification:
- The MTTS spec's exchange is three distinct values (client name, terminal type, `MTTS <n>`), and the client signals the end by repeating the last value. A compliant client therefore needs exactly 4 `SEND`s: three to collect, plus one to elicit the confirming repeat. That makes 4 the smallest bound that never cuts a compliant cycle short. For a compliant client, the bound never fires before the repeat rule (AC5a) does.
- A plain RFC 1091 client that repeats its single terminal type ends at `SEND` 2 by the repeat rule.
- A non-compliant client that never repeats costs at most 4 × 6 outbound bytes and 4 `IS` parses. Then the handler stops (AC5b).

S6 case (b) is written against `max_sends/0`, and its fixture sends 5 distinct values.

Rejected: 3. It also collects all three values, but it never sees the spec's end-of-list repeat. That would make the bound, not the repeat, the normal end for every compliant client, which hides misbehaving clients.

Rejected: a larger or configurable bound. It adds no information under the spec, and it lets a hostile client hold the cycle open longer.

### Decision: capture rules, the result shape, and unsolicited `IS`

- An `SB 24` body of `<<0, payload::binary>>` is an `IS`. Any other body is ignored and never advances the cycle. That covers an empty body, `<<1, …>>` (`SEND` from the client) and any other first byte. An `IS` with an empty payload (`SB 24 IS SE`) is the value `""`.
- **Repeat.** An `IS` whose payload is byte-for-byte equal to the last captured payload closes the cycle with reason `:repeat`, and it is **not** appended. So `raw` holds the distinct values, as S6a and S11 require.
- **Bound.** Otherwise the payload is appended to `raw`. If `sends == max_sends()`, the cycle closes with reason `:bound`; otherwise the next `SEND` is pushed.
- **Unsolicited `IS` / `SB 24` with no cycle in progress.** This covers phase `:probing` (no `WILL` yet, option still `:no` or `:wantyes`), `:closed` and `:reported`. Such an `IS` is **ignored**:
  - it is not recorded and sends nothing;
  - it never crashes;
  - `decode/2` returns `{:pass, state}`.

  The one exception: in phase `:closed`, any `SB 24` flushes the pending frame (see the AC8 decision). Rejected: treating an unsolicited `IS` as the start of a capture. It would let a client inject values the server never asked for and break the one-cycle-per-connection rule.
- **Fields.** `raw` is stored as raw binaries, without UTF-8 validation (AC9c):
  - `client_name` is `Enum.at(raw, 0)` and `terminal_type` is `Enum.at(raw, 1)`; a missing entry is `nil`;
  - `flags` and `bitvector` come from `AlchemyMtts.Flags.parse(Enum.at(raw, 2))`;
  - when that third payload is missing or does not parse, `flags` is `%{}` and `bitvector` is `nil`.
- **Result.** The result is a plain map: `%{client_name: binary | nil, terminal_type: binary | nil, flags: %{atom => boolean}, bitvector: non_neg_integer | nil, raw: [binary]}`. `bitvector` is added beyond the AC10 keys so S7's "raw integer preserved" has a home.
- **One cycle per connection.** After the cycle closes, a later `WILL 24` is accepted (`QMethod.inbound/3` with `accept? = true`), but no new cycle starts.

### Decision: AC8's quiet timeout is a lazy deadline checked on inbound events, and the frame is flushed on the next claimable event

Verified above: the handler can receive no timer or tick. Neither core timer can serve AC8. The negotiation timer is not armed once option 24 is `:yes`, and the idle timer closes the connection without calling any handler. A real timer delivered through `push/2` → `encode/2` could close the cycle on time, but it still could not emit the session frame, which only `decode/2` can. So with no core change, the frame always waits for an inbound event. A timer process per connection would add nothing observable. The mechanism is therefore:

- **Quiet deadline.** Each `SEND` sets `deadline = System.monotonic_time(:millisecond) + quiet_ms`. `:quiet_ms` is a handler opt, a positive integer, default `5_000`, matching the committed `negotiation_timeout_ms`, so a client gets the same window to answer a `SEND` as to answer an offer. At the start of **every** `decode/2` call, if `phase == :awaiting` and the deadline has passed, the cycle closes with reason `:quiet` and the values collected so far. An `IS` that arrives after the deadline is therefore not captured.
- **Other closing paths outside `decode/2`.**
  - `WONT 24` (AC7) closes the cycle with reason `:refused` and `raw: []`; while a cycle is running, it closes with whatever was collected.
  - `{:timeout, 24}` from core's offer timer closes it with reason `:timeout` and `raw: []`, after `QMethod.timeout/3` on `:him`.
  - Both set phase `:closed` and keep the result pending.
- **Flush.** A pending result (phase `:closed`) is delivered from `decode/2` on the first event this handler may claim without taking anything from a sibling, then phase becomes `:reported`:
  - `{:line, l}` → `{:frames, [{:mtts, result}, {:line, l}], state}`. These are exactly the frames core would have produced had every handler passed, plus the MTTS frame first;
  - `{:command, c}` → `{:frames, [{:mtts, result}], state}`;
  - `{:subnegotiation, 24, _}` → `{:frames, [{:mtts, result}], state}`. The payload is ignored;
  - `{:subnegotiation, other, _}` → `{:pass, state}`. A sibling's subnegotiation is never claimed (AC11), so the result stays pending.
- **In-band closes** (`:repeat`, `:bound`) happen inside `decode/2` on the `SB 24` that ends the cycle, and return `{:frames, [{:mtts, result}], state}` at once.
- A completely silent client never produces another inbound event. The idle timer then closes the connection normally, with no crash and no frame. That is the only way to "not hang" without a core change, and S9 asserts it.

S9's QA-plan test note ("uses the connection's existing idle/negotiation timeout machinery from T3, not a new timer") holds in this sense: no new timer or process is added for AC8. Core's negotiation timer drives the unanswered-offer case, core's idle timer ends the fully silent case, and the quiet deadline is a stored timestamp, not a timer.

Rejected: a timer process that pushes `{:alchemy_mtts, :quiet, n}` into `encode/2`. It closes the state on time but still cannot emit the frame. It adds a process per connection and stale-token handling for no observable gain.

Rejected: forging a transport event or reading the connection state with `:sys.get_state/1` to reach the session. Both depend on core internals.

Rejected: a core `handle_info`/tick callback for handlers. It is the clean long-term fix, but it is out of scope (no core change). It is listed under Risks.

### Decision: the S14 live boot uses the T6 `:peer` pattern on `MUD_PORT`, and the default config is unchanged

S14 boots a fresh `:peer` through the plugin's own `AlchemyMtts.TestPeer.with_live_peer(plugins, overrides, callback)` in `apps/alchemy_mtts/test/support/test_peer.ex`. It is a copy of `AlchemyTelnet.TestPeer.with_live_peer/2` with the plugin list as a parameter. It does the following:
1. starts a `:peer` with the parent's code paths;
2. copies the env of `:alchemy_core`, `:alchemy_runtime`, `:logger`, `:ecto`, `:ecto_sql`, `:postgrex` and `:db_connection`;
3. deep-merges the overrides;
4. sets `:alchemy_runtime, :plugins` to `plugins` last;
5. runs `ensure_all_started(:alchemy_core)`;
6. always calls `:peer.stop/1`.

The test passes `[:alchemy_mtts]` and `[{:alchemy_core, AlchemyCore.TcpListener, [port: mud_port, connection: [protocol_handlers: [:mtts]]]}]`.

`mud_port` is `Application.fetch_env!(:alchemy_core, :mud_port)`. The test asserts it equals `String.to_integer(System.fetch_env!("MUD_PORT"))`, which comes from `.env.worktree`. No port number appears in any file.

Rejected: reusing `AlchemyTelnet.TestPeer`. It hard-codes `[:alchemy_telnet]`, and editing it is out of scope.

Rejected: enabling the plugin in `config.exs`. It would break `plugin_list_test.exs` and turn a protocol plugin on by default, which is a product decision.

### Package and interfaces

**App.** `apps/alchemy_mtts/mix.exs` is a copy of `apps/alchemy_telnet/mix.exs` with these differences:
- `app: :alchemy_mtts`;
- `env: [plugin_manifest: AlchemyMtts.Manifest]`;
- deps `[{:alchemy_core, in_umbrella: true}, {:alchemy_telnet, in_umbrella: true}]`;
- `elixirc_paths(:test) == ["lib", "test/support"]`.

It has no `mod:` and starts no processes. `test/test_helper.exs` matches `alchemy_telnet`'s: it calls `Alchemy.TestSupport.setup_database!([])` through `apply/3`, then `ExUnit.start()`. No migrations.

**Manifest.** `AlchemyMtts.Manifest` (`@behaviour Alchemy.Plugin`), `manifest/0`:

```elixir
%Alchemy.Plugin.Manifest{
  id: :mtts,
  version: "0.1.0",
  contract_version: Alchemy.Plugin.contract_version(),
  registrations: [
    %Alchemy.Plugin.Registration{type: :protocol_handlers, key: :mtts,
      owner: :mtts, module: AlchemyMtts.Handler,
      contract_version: Alchemy.Plugin.contract_version(), metadata: []}
  ]
}
```

`requires` stays `[]`. `QMethod` is a library dependency, not a plugin requirement.

**Flags.** `AlchemyMtts.Flags` is pure:

```elixir
@table [{1, :ansi}, {2, :vt100}, {4, :utf8}, {8, :colors_256}, {16, :mouse_tracking},
        {32, :osc_color_palette}, {64, :screen_reader}, {128, :proxy}, {256, :truecolor},
        {512, :mnes}, {1024, :mslp}, {2048, :ssl}]

decode(non_neg_integer) :: %{atom => boolean}   # all 12 keys, bits outside the table ignored
parse(binary | nil) :: {:ok, %{bitvector: non_neg_integer, flags: %{atom => boolean}}} | :error
```

`parse/1` accepts exactly `"MTTS "` followed by one or more ASCII digits and nothing else. It returns `:error` for `nil`, for a missing or non-numeric remainder, for a sign, for trailing bytes, and for any non-binary input. It never raises.

**Handler.** `AlchemyMtts.Handler` (`@behaviour Alchemy.Protocol.Handler`):

- `options/0` returns `[24]`.
- `max_sends/0` returns `4`.
- `init(opts)` takes a keyword list, either registration metadata or `{AlchemyMtts.Handler, opts}` in `:handlers`:
  - `:quiet_ms` is a positive integer, default `5_000`;
  - `:notify` is a pid or `nil`, default `nil`.

  It returns `{:ok, state, [{:do, 24}]}` from `QMethod.request(QMethod.new(), :him, 24, :enable)`. No opt disables the offer (AC2).
- The state is `%AlchemyMtts.Handler{q, phase, raw, sends, deadline, quiet_ms, notify, result}`:
  - `phase` is one of `:probing | :awaiting | :closed | :reported`;
  - `raw` is in arrival order.
- `negotiate/2`:

| Event | Before (`:him`, 24) | Action |
|---|---|---|
| `{:will, 24}` | `:wantyes` (normal or crossed) | `QMethod.inbound` → `:yes`. If phase is `:probing`: emit `SEND`, `sends = 1`, set the deadline, phase `:awaiting` |
| `{:will, 24}` | `:no` (after a timeout or refusal) | `QMethod.inbound(…, true)` → `[{:do, 24}]`. The phase is already `:closed`/`:reported`, so no `SEND` |
| `{:wont, 24}` | any | `QMethod.inbound`. If phase is `:probing`/`:awaiting`, close with `:refused` |
| `{:timeout, 24}` | any | `QMethod.timeout(q, :him, 24)`. If phase is `:probing`, close with `:timeout` |
| `{:do, 24}` / `{:dont, 24}` | — | `QMethod.inbound(…, false)` → `[{:wont, 24}]` or `[]`. We never send our own terminal type |

  When `notify` is set, after each call it sends `{:alchemy_mtts, :negotiated, event, QMethod.state(q, :him, 24)}`.
- `decode/2` runs these steps in order:
  1. Apply the quiet-deadline check.
  2. If phase is `:closed`, flush per the AC8 decision.
  3. If the event is `{:subnegotiation, 24, <<0, payload::binary>>}` and phase is `:awaiting`, apply the capture rules: repeat → close; otherwise append → bound close or push the next `SEND`.
  4. Return `{:pass, state}` for everything else.

  Notify messages:
  - `{:alchemy_mtts, :captured, raw}` after each appended `IS`;
  - `{:alchemy_mtts, :closed, reason, result}` when the cycle closes, where `reason` is one of `:repeat | :bound | :quiet | :refused | :timeout`.

  It never raises on any binary.
- `encode/2`: `{:alchemy_mtts, :send, n}` is handled as in the push decision; everything else returns `:pass`.
- `output_transform/1` is not defined.

### Invariants

- No file under `apps/alchemy_core/**`, `apps/alchemy_telnet/**`, `config/**` or the root `mix.exs` changes. `mix.lock` changes only if Mix writes it. No hex dependencies are added.
- `alchemy_core`'s compiled `.app` closure never reaches `:alchemy_mtts` (S1).
- The handler answers, consumes and mutates only option 24 events. For any other option's subnegotiation it returns `{:pass, state}`. It claims a line or command only to flush its one pending frame, and then the frames always include the default `{:line, l}`.
- Each connection sends at most one `DO 24`, at most `max_sends()` `SEND`s, and exactly one `{:mtts, _}` frame, which is never emitted before the cycle closes.
- `AlchemyTelnet.QMethod` is the only option-24 negotiation state. The handler holds no `:wantyes`/`:yes` table of its own.
- No hard-coded port. S14 reads `MUD_PORT`; everything else binds 0.
- Every existing T29, T2, T3, T6 and T32 test stays green.

### Commands and setup

From the umbrella root:
1. `bin/setup`.
2. `set -a; . ./.env.worktree; set +a; mix test`.
3. `MIX_ENV=test mix compile --warnings-as-errors`.
4. `mix format --check-formatted`.

Postgres on `DB_PORT` is needed only because booting `:alchemy_core` (S14, `test_helper.exs`) starts `Alchemy.Repo`.

## Waves

The plan runs in four waves:
1. Task 1 scaffolds `apps/alchemy_mtts` and writes every failing scenario test, S1–S14.
2. Task 2 builds the pure `AlchemyMtts.Flags` module.
3. Task 3 builds the handler and manifest, which call `Flags`.
4. Task 4 adds the README "MTTS" subsection.

No two tasks share a wave. Task 3 calls `Flags`, and `--warnings-as-errors` rejects a call to an undefined module, so Tasks 2 and 3 cannot run in parallel. Task 4 describes behaviour that Task 3 must land first.

### Task 1. Scaffold `apps/alchemy_mtts` and write failing tests for S1–S14
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_mtts/mix.exs, apps/alchemy_mtts/.formatter.exs, apps/alchemy_mtts/test/test_helper.exs, apps/alchemy_mtts/test/support/test_peer.ex, apps/alchemy_mtts/test/support/fixtures.ex, apps/alchemy_mtts/test/support/mtts_wire.ex, apps/alchemy_mtts/test/mtts_registration_test.exs, apps/alchemy_mtts/test/mtts_offer_test.exs, apps/alchemy_mtts/test/mtts_send_cycle_test.exs, apps/alchemy_mtts/test/mtts_cycle_capture_test.exs, apps/alchemy_mtts/test/mtts_cycle_termination_test.exs, apps/alchemy_mtts/test/mtts_flag_decode_test.exs, apps/alchemy_mtts/test/mtts_degraded_wont_test.exs, apps/alchemy_mtts/test/mtts_degraded_partial_test.exs, apps/alchemy_mtts/test/mtts_malformed_payload_test.exs, apps/alchemy_mtts/test/mtts_session_frame_test.exs, apps/alchemy_mtts/test/mtts_sibling_coexistence_test.exs, apps/alchemy_mtts/test/mtts_crossed_offer_test.exs, apps/alchemy_mtts/test/mtts_live_boot_test.exs, mix.lock
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13, S14

Create the app skeleton described under "Package and interfaces": `mix.exs`, `.formatter.exs` and `test_helper.exs`. Add **no** `lib/` modules. Tests and support reach `AlchemyMtts.Manifest`, `AlchemyMtts.Handler` and `AlchemyMtts.Flags` only through module attributes and `apply/3`, so that `MIX_ENV=test mix compile --warnings-as-errors` passes while every new test fails at runtime. This is the T3/T6 Task 1 pattern, and it proves A1.

Support modules:
- `test/support/mtts_wire.ex` holds `AlchemyMtts.Wire` byte helpers: `do24/0`, `will24/0`, `wont24/0`, `send24/0` (`<<255, 250, 24, 1, 255, 240>>`) and `is(payload)` (`IAC SB 24 0 payload IAC SE`, with `0xFF` doubled).
- `test/support/fixtures.ex` holds `AlchemyMtts.TestSibling` (`Alchemy.Protocol.Handler`), a local copy of T6's sibling:
  - it owns option 201 and accepts `DO 201` with `WILL 201`;
  - it sends `{:sibling, :negotiated, event}` and `{:sibling, :decoded, event}` to `opts[:notify]`;
  - `decode({:subnegotiation, 201, bin}, s)` returns `{:frames, [{:sibling_sb, bin}], s}`.
- `test/support/test_peer.ex` holds `AlchemyMtts.TestPeer.with_live_peer/3`, as in the S14 decision.

Use `AlchemyCore.TestPipeline` `:test_transport` unless stated otherwise, with `session: {AlchemyCore.TestSession, notify: self()}`. In every connection test, first receive and assert the init `IAC DO 24`. Per-scenario assertions:

| Id | Assertions |
|---|---|
| S1 | `AlchemyMtts.Manifest.manifest()` has `id: :mtts`, a binary `version`, `contract_version == Alchemy.Plugin.contract_version()` and `requires == []`. `AlchemyCore.PluginLoader.load([:alchemy_mtts])` returns `{:ok, snap}` with exactly one `:protocol_handlers` registration: `key: :mtts`, `owner: :mtts`, `module: AlchemyMtts.Handler`, and `module.options() == [24]`. Walk the transitive `:applications` closure of `Application.app_dir(:alchemy_core, "ebin/alchemy_core.app")`, as T6's S1 does, and assert `:alchemy_mtts` is absent. Also assert `snap.ids == [:mtts]`, which shows the `:alchemy_telnet` dependency registers nothing. |
| S2 | Handlers `[AlchemyMtts.Handler]` (no opts) and, separately, `[{AlchemyMtts.Handler, quiet_ms: 100, notify: self()}]`. In both, the first bytes received are exactly `IAC DO 24`, and nothing else arrives within 200 ms. `Connection.info(conn).options[24].remote == :wantyes`. |
| S3 | Use `AlchemyCore.TestEchoSession` and handlers `[{AlchemyMtts.Handler, notify: self()}, {AlchemyCore.TestProtocol.Line, notify: nil}]`; MTTS passes lines while `:probing`, so Line encodes the echo. In one chunk, send `"hello\r\n" <> IAC WILL 24`. Assert that the received byte stream is exactly `do24() <> "<<hello>>\r\n" <> send24()`, with nothing more for 200 ms. Assert `{:alchemy_mtts, :negotiated, {:will, 24}, {:yes, :empty}}`. |
| S4 | Fresh connection with handlers `[{AlchemyMtts.Handler, notify: self()}]`. Send `IAC WONT 24` and assert no bytes for 300 ms. Assert `options[24].remote == :no` and `{:alchemy_mtts, :closed, :refused, _}`. |
| S5 | `notify: self()`. After `WILL 24` → `send24()`, send `is("Mudlet")` → assert `send24()` and `{:alchemy_mtts, :captured, ["Mudlet"]}`. Send `is("XTERM-256COLOR")` → `send24()` and `captured ["Mudlet", "XTERM-256COLOR"]`. Send `is("MTTS 13")` → `send24()` (the 4th) and `captured [.., "MTTS 13"]`. Assert no `{:mtts, _}` session frame yet. |
| S6 | (a) Continue S5's sequence, then send `is("MTTS 13")` again. Assert no bytes for 300 ms, `{:alchemy_mtts, :closed, :repeat, %{raw: [three distinct]}}`, and exactly 4 `send24()` received in total. (b) Fresh connection: answer each `SEND` with distinct `"v1"`, `"v2"`, …. Assert exactly `AlchemyMtts.Handler.max_sends()` `SEND`s arrive, and after the `IS` answering the last one, no further bytes for 300 ms. Send a 5th distinct `is("v5")` and assert still no bytes, `{:alchemy_mtts, :closed, :bound, %{raw: raw}}` with `length(raw) == max_sends()`, and no `"v5"` in `raw`. |
| S7 | Pure unit tests on `AlchemyMtts.Flags`, with no connection. For each of the 12 table bits, `decode(bit)` has exactly one `true`, under the documented atom. `decode(0)` is all `false`. `decode(4095)` is all `true`. `decode(4097) == decode(1)`. Each result has exactly the 12 keys. `parse("MTTS 4097") == {:ok, %{bitvector: 4097, flags: decode(1)}}`. `parse/1` returns `:error` for `"MTTS"`, `"MTTS "`, `"MTTS x1"`, `"MTTS -1"`, `"MTTS 1 "`, `"mtts 1"`, `nil` and `<<255, 0>>`. |
| S8 | Handlers `[{AlchemyMtts.Handler, notify: self()}]`. Send `IAC WONT 24`, then `"look\r\n"`. Assert no wire bytes besides the init `DO 24`. Assert the session receives `{:mtts, %{client_name: nil, terminal_type: nil, flags: %{}, bitvector: nil, raw: []}}` and then `{:line, "look"}`, in that order. A second line `"again\r\n"` yields only `{:line, "again"}`. Assert `Process.alive?(conn)`. |
| S9 | (a) **Quiet.** Use `quiet_ms: 100` and `notify: self()`. Send `WILL 24` → `send24()`, then `is("Mudlet")` → `send24()`. Wait 250 ms with no bytes, then send `"look\r\n"`. Assert `{:session_frame, _, {:mtts, %{client_name: "Mudlet", terminal_type: nil, flags: %{}, raw: ["Mudlet"]}}}`, then `{:line, "look"}`, and `{:alchemy_mtts, :closed, :quiet, _}`. A late `is("xterm")` draws no bytes and no second `{:mtts, _}`. (b) **Unanswered offer.** Use `negotiation_timeout_ms: 100`. Send nothing for 250 ms, then send `"look\r\n"`. Assert `{:alchemy_mtts, :closed, :timeout, _}` and the all-`nil` `{:mtts, …}` frame before `{:line, "look"}`. Then send `IAC WILL 24` and assert exactly `IAC DO 24` back and no `SEND` within 300 ms. (c) **Silent client.** Use `idle_timeout_ms: 300` and `quiet_ms: 100`. After `WILL 24`, `SEND` and one `is("Mudlet")`, send nothing. Monitor the connection and assert it exits with `:normal` within 1 s, with no crash log and no `{:mtts, _}` frame. |
| S10 | Each case runs a fresh connection and answers `SEND` 1 with the case input. (a) `"Mudlet"`, `"xterm"`, `"MTTS notanumber"`, repeat: the frame has `flags: %{}`, `bitvector: nil`, `client_name: "Mudlet"`. (b) `is("")` first: it is captured as `""`, and the cycle continues with a `SEND`. Also send a bare `IAC SB 24 IAC SE` (empty body) and `IAC SB 24 1 IAC SE` (`SEND` from the client) while awaiting: they are ignored, add nothing to `raw` and draw no `SEND`. (c) `is(<<0xC3, 0x28, 0xFF, 0x80>>)` first: `raw` holds exactly `<<0xC3, 0x28, 0xFF, 0x80>>` and `client_name` equals it. (d) `max_frame_bytes: 1_024`, `:truncate`: an `IS` whose payload is 4 KiB of `"a"`. It is captured truncated, so `byte_size(hd(raw)) == 1_023`. Finish the cycle with `"xterm"`, `"MTTS 1"` and a repeat, and assert the `:repeat` close and the frame. In every case, the connection stays alive and later lines still round-trip. (e) **Unsolicited.** Before `WILL 24`, send `is("early")`: no bytes, no `captured`, no crash. After the cycle reports, send `is("late")`: no bytes and no second frame. |
| S11 | Handlers `[{AlchemyMtts.Handler, notify: self()}]`. Run the full happy path: `"Mudlet"`, `"XTERM-256COLOR"`, `"MTTS 13"`, then `"MTTS 13"`. Assert `refute_received {:session_frame, _, {:mtts, _}}` before the repeat is sent. After it, receive exactly one `{:session_frame, _, {:mtts, r}}` with `client_name: "Mudlet"`, `terminal_type: "XTERM-256COLOR"`, `bitvector: 13`, `flags == Flags.decode(13)` (`ansi`, `utf8` and `colors_256` `true`, the rest `false`) and `raw == ["Mudlet", "XTERM-256COLOR", "MTTS 13"]`. Then send `"look\r\n"` and assert only `{:line, "look"}` follows. |
| S12 | Handlers `[{AlchemyMtts.Handler, notify: self()}, {AlchemyMtts.TestSibling, notify: self()}]`, with MTTS **first**. Interleave: `WILL 24`, `IAC DO 201` (→ `IAC WILL 201` and `{:sibling, :negotiated, {:do, 201}}`), `is("Mudlet")`, `IAC SB 201 "a" IAC IAC "b" IAC SE` (→ `{:session_frame, _, {:sibling_sb, <<"a", 255, "b">>}}`), then finish the MTTS cycle. Assert the `{:mtts, _}` frame and the sibling frame both arrive intact. Assert no `{:alchemy_mtts, :negotiated, {_, 201}, _}`. Assert the sibling's notifications never mention option 24 (its `negotiate/2` is never called for 24). Assert `options[201].local == :yes` and `options[24].remote == :yes`. Also open a connection where the MTTS cycle is `:closed` (`WONT 24`), then send the sibling SB first: the sibling frame arrives, and the pending `{:mtts, _}` comes only with the next line. |
| S13 | Handlers `[{AlchemyMtts.Handler, notify: self()}]`. Before reading anything, send one chunk `IAC WILL 24 <> IAC WILL 24`, which crosses the server's `DO 24`. Assert the total wire output is exactly `IAC DO 24 <> send24()` within 500 ms: no second `DO`, no `DONT`, no second `SEND`. Assert exactly one `{:alchemy_mtts, :negotiated, {:will, 24}, {:yes, :empty}}`, so core swallowed the duplicate. Then complete the cycle (`"a"`, `"b"`, `"MTTS 1"`, repeat) and assert the frame. Assert `AlchemyMtts.Handler`'s `.beam` imports `AlchemyTelnet.QMethod` (`:beam_lib.chunks(path, [:imports])` contains `{AlchemyTelnet.QMethod, :inbound, 3}` and `{AlchemyTelnet.QMethod, :request, 4}`), which proves the reused helper and not an ad hoc machine. |
| S14 | `async: false`, `@moduletag :live_boot`. Read `mud_port`, assert it equals the env value, then bind and release it to precheck that it is free. Call `AlchemyMtts.TestPeer.with_live_peer([:alchemy_mtts], [{:alchemy_core, AlchemyCore.TcpListener, [port: mud_port, connection: [protocol_handlers: [:mtts]]]}], cb)`, and assert `ensure_all_started` returned `{:ok, _}`. From the parent, run `:gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)`. Receive `IAC DO 24`, send `IAC WILL 24`, and receive `send24()`. Send `is("Mudlet")` → `send24()`, `is("xterm")` → `send24()`, `is("MTTS 13")` → `send24()`, then `is("MTTS 13")`, and assert no bytes for 300 ms. |

Finish with `MIX_ENV=test mix compile --warnings-as-errors` passing and every new test failing for the missing modules, not for a typo. Commit `mix.lock` only if Mix changed it.

### Task 2. Implement the MTTS bitvector decoder
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_mtts/lib/alchemy_mtts/flags.ex
**Covers:** S7

Implement `AlchemyMtts.Flags` exactly as specified under "Package and interfaces":
- `@table` holds the AC6 bit table, with the documented atom names;
- `decode/1` always returns all 12 keys and ignores bits outside the table;
- `parse/1` accepts only `"MTTS " <> digits`, returns `{:ok, %{bitvector, flags}}` or `:error`, and never raises on any input.

The `@moduledoc` lists the table and links the MTTS spec. `mtts_flag_decode_test.exs` must be fully green. Do not edit Task 1 tests.

### Task 3. Implement the MTTS handler and manifest
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2
**Files:** apps/alchemy_mtts/lib/alchemy_mtts/handler.ex, apps/alchemy_mtts/lib/alchemy_mtts/manifest.ex
**Covers:** S1, S2, S3, S4, S5, S6, S8, S9, S10, S11, S12, S13, S14

Implement `AlchemyMtts.Manifest` and `AlchemyMtts.Handler` per "Package and interfaces" and every decision above:
- `init/1` requests `:him` 24 through `QMethod`;
- `SEND` starts on the transition to `:yes` while phase is `:probing`;
- later `SEND`s go through `Task.start` → `Connection.push(self(), {:alchemy_mtts, :send, n})` → `encode/2`;
- the capture rules apply, with `@max_sends 4`;
- the quiet check is a lazy deadline at the top of `decode/2`, and the flush rules are line, command or `SB 24` only;
- unsolicited `IS` is ignored;
- one cycle runs per connection;
- the notify messages are exactly as specified.

The `@moduledoc` documents the opts, the frame shape, why the bound is 4, and the handler-ordering note from Risks.

Change nothing under `apps/alchemy_core`, `apps/alchemy_telnet` or `config`. Run `set -a; . ./.env.worktree; set +a; mix test`, `MIX_ENV=test mix compile --warnings-as-errors` and `mix format --check-formatted`. All of S1–S14 and every existing test must pass. Do not edit Task 1 tests. A failing S3, S6 or S13 is a handler bug, not a reason to loosen the test.

### Task 4. Document the MTTS plugin
**Role:** tech-writer
**Tier:** pool
**Wave:** 4
**Depends on:** 2, 3
**Files:** README.md
**Covers:** S1, S6, S7, S9, S11, S14

Add one `### MTTS` subsection to `README.md`, under `## Telnet socket server`, after `### Baseline Telnet options` and before `## Plugins`. Add **only** that subsection. Do not edit surrounding text. T10 (NAWS), T12 (ECHO) and T16 (EOR) add sibling subsections in parallel, so keep the block self-contained to make merges trivial. It should cover:
- the `apps/alchemy_mtts` app, plugin ID `:mtts` and registration key `:mtts`, and that it uses `AlchemyTelnet.QMethod` without needing `:alchemy_telnet` in the plugin list;
- how to enable it: add `:alchemy_mtts` to `config :alchemy_runtime, :plugins` and `:mtts` to `connection: [protocol_handlers: [...]]`. It is off by default;
- the wire exchange: `DO 24`, `WILL 24`, then up to 4 `SB 24 SEND` requests and the end on a repeat, with why the bound is 4;
- the `{:mtts, %{client_name, terminal_type, flags, bitvector, raw}}` session frame, with the flag table;
- the `:quiet_ms` and `:notify` opts;
- that the frame is delivered on the next inbound line or command after a refusal, a timeout or a quiet close, and never for a client that stays silent until the idle timeout;
- the ordering note: list `:mtts` after any protocol handler that decodes lines.

Do not touch code or tests.

## Risks

- **Frame delivery needs an inbound event.** Without a handler tick in core, a quiet, refused or timed-out cycle reports only when the client next sends a line or command, or `SB 24`. A client silent until the idle timeout never reports. A core handler `handle_info`/tick callback would fix this. It is a cross-cutting change for the user to schedule and is not done here.
- **Handler ordering.** The flush claims one line event and returns `[{:mtts, r}, {:line, l}]`. A line-decoding handler listed **after** MTTS (including anything in `connection: [handlers: …]`, which always follows `protocol_handlers`) misses that one line, and the session sees the raw `{:line, l}`. A line decoder listed **before** MTTS halts first, so MTTS flushes only on a command or `SB 24`. Task 4 documents "list `:mtts` after line decoders". Revisit with the core tick.
- **Encode-order coupling.** A follow-up `SEND` relies on every handler before MTTS returning `:pass` for `{:alchemy_mtts, :send, n}`. A handler that encodes every term would swallow it, and the cycle would then end at the quiet deadline. Every current handler passes unknown terms.
- **Late answers.** An `IS` arriving after `quiet_ms` (default 5 s) is dropped, and a `WILL 24` after the offer timer does not restart the cycle. Slow links may lose MTTS data. Both limits come from the AC5/AC7 rules and are deliberate.
- **Wrap-around clients.** A client that answers the 4th `SEND` with its first value is recorded with `raw` of length 4 and ends by the bound. This is a QA-plan scope limit.
- **Core test-support coupling.** The tests use `AlchemyCore.TestPipeline` and `TestSession`. A change there that breaks this app is caught by umbrella `mix test`.
- **Port contention (A3).** S14 binds `MUD_PORT`, as do T3's S2 and T6's S8. Its precheck makes contention fail loudly rather than flake.

## Unresolved

- Whether core should gain a handler tick or `handle_info` callback, so AC8 can report without waiting for client input. This is a cross-cutting core decision for the user. It is not needed for this task's ACs as pinned above.
- Whether the `alchemy` release should include `:alchemy_mtts` and enable it by default. That is a product decision, deliberately left out.
