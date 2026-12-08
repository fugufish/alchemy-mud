# Plan: Protocol plugin: MTTS
**Status:** Approved
**Task:** T9 Protocol plugin: MTTS (#9)
**PRD:** GitHub issue #9@b44981a

## Global constraints

Source of truth: `qa-plan.md`, re-approved at `68026eb` (AC1–AC18, S1–S19). The revision adds a user-approved additive core hook. Every scenario is automated, and none is user-facing. There is no PRD, architecture or UX document. No seed data, sign-off accounts, flags or `.maestro/signoff/*.local.json` are needed.

This revision replaces draft `d077887`. Plan review (reviewer run `20261207T221334-reviewer-d33539`) found three problems with that draft:
- **Blocking:** the frame was not emitted when the cycle ended on `WONT`, a timeout or silence;
- **Blocking:** piggybacking the frame on a line stole that line from later handlers;
- **Important:** the `Task` + `Connection.push/2` `SEND` mechanism raced with the cycle state.

The core hook removes all three. Removed from the draft: the `Task`/`push` `SEND` path, the deferred-frame-on-line flush, the `:closed` pending phase, and the "list `:mtts` after line decoders" README instruction.

**Scope.**
1. **Core hook (AC14–AC18).** An additive extension of `Alchemy.Protocol.Handler` and its dispatch in `AlchemyCore.Connection` and `AlchemyCore.Connection.Negotiation`. Every existing return shape keeps its meaning:
   - `decode/2` may return `{:pass, frames, outs, state}`;
   - `negotiate/2` may return `{:ok, state, outs, frames}`;
   - a new optional `flush/1` runs on idle timeout.
2. **New app `apps/alchemy_mtts`.** A T2 plugin that registers one `:protocol_handlers` handler owning option 24 (TTYPE, RFC 1091):
   - it offers `DO 24` and runs the MTTS `SEND`/`IS` cycle;
   - it reports exactly one `{:mtts, result}` session frame per connection;
   - it reuses `AlchemyTelnet.QMethod` for option-24 negotiation state.

Out of scope:
- `Connection.encode/2` and its dispatch. Sibling T16 (EOR) is adding a fallback clause there;
- `Connection.request_option/3`, `Negotiation.request/4` and a `:wantno` state. Sibling T12 (ECHO) is adding them;
- any other change under `apps/alchemy_core/**`, beyond the three files named in Task 2;
- any change under `apps/alchemy_telnet/**`, `config/**`, the root `mix.exs` or the releases. The plugin is **not** enabled by default;
- any change to existing tests or to `apps/alchemy_core/test/support/**`. T12 and T16 may edit support files, so the new core tests define their fixtures inline;
- what a game session does with the `{:mtts, result}` frame;
- wrap-around detection, a QA-plan scope limit;
- README content other than one "MTTS" subsection. T10, T12 and T16 add their own in parallel.

### Verified project facts

Checked on this worktree at `68026eb`. The code is unchanged since `d6d09b1`; only `qa-plan.md` moved. These describe the current code; they are not proposals.

- **Handler contract.** `Alchemy.Protocol.Handler` (`apps/alchemy_core/lib/alchemy/protocol/handler.ex`) declares `options/0`, `init/1`, `negotiate/2` → `{:ok, state, outs}`, `decode/2` → `{:frames, frames, state} | {:pass, state}`, and `encode/2`. Its only optional callback is `output_transform/1`. Under the current shapes:
  - `decode/2` cannot send bytes;
  - `negotiate/2` cannot emit session frames.
- **Connection dispatch** (`apps/alchemy_core/lib/alchemy_core/connection.ex`):
  - `run_event/2` (lines 294–302) sends option verbs to `Negotiation.inbound/3` and then `apply_ops/2`. It sends every other event to `decode/2`, then `handle_frames/2`.
  - `decode/2` (304–324) reduces over the handlers and halts on the first `{:frames, …}`. If every handler passes, it returns `[{:line, l}]` for a line and `[]` otherwise.
  - `apply_ops/2` (384–) handles `{:send, iodata}` and `{:transform, t}`.
  - The negotiation-timeout clause (212–219) runs `Negotiation.timeout/5` and then `apply_ops/2`.
  - The idle-timeout clause (221–224) calls `close_transport/1` and returns `{:stop, :normal, state}` without calling any handler.
  - `encode/2` (359–) is not touched by this plan.
- **Negotiation** (`apps/alchemy_core/lib/alchemy_core/connection/negotiation.ex`):
  - Private `call/5` (146–) is the single place `module.negotiate/2` is invoked, for both `inbound/3` (via `owned/6`) and `timeout/5`. It pattern-matches `{:ok, state, outs}`. It returns `ops ++ out_ops ++ transform_ops`, where `transform_ops` comes from `gate/4`.
  - `insert_before_transform/2` splits ops into `{:send, _}` and the rest, so a core refusal lands before any non-send op.
  - `emit/2` (57) is public and applies `init/1`-style outs, including `{:subnegotiation, opt, iodata}`. A positive verb on a `:no` side sets `:wantyes` and arms a timer.
- **No handler tick.** Without the hook, `negotiate/2` is the only callback driven by time, and only through core's offer timer (`{:timeout, opt}` while `:wantyes`). The idle timer stops the connection without calling any handler, and `handle_info/2` drops unknown messages. This motivates the approved hook.
- **Option 24 under core**, after `init/1` emits `{:do, 24}`:

  | Inbound | Remote side | Core action |
  |---|---|---|
  | `WILL 24` | `:wantyes` | sets `:yes` and calls `negotiate({:will, 24})` |
  | `WILL 24` | `:yes` | returns `[]` without calling the handler |
  | `WILL 24` | `:no` | calls the handler and refuses unless it emits `{:do, 24}` |
  | `WONT 24` | `:wantyes` | sets `:no` and calls the handler, sending nothing |
- **`AlchemyTelnet.QMethod`** is pure and option-agnostic: `new/0`, `state/3`, `request/4`, `inbound/3`, `timeout/3`. `request(q, :him, 24, :enable)` gives `{:wantyes, :empty}` and `[{:do, 24}]`. `inbound(:will)` from `:wantyes` gives `{:yes, :empty}` and `[]`. From `:no` with `accept? = true`, it gives `[{:do, 24}]`.
- **The `:alchemy_telnet` dependency is sound.**
  - `PluginLoader.load/1` only calls `Application.load/1` on the configured apps. It reads requirements from `Manifest.requires`, not from `.app` `:applications`, and never calls `ensure_all_started`.
  - `alchemy_telnet` has no `mod:`.
  - So `{:alchemy_telnet, in_umbrella: true}` puts `QMethod` on the code path without registering `:telnet_baseline` or requiring it in `:plugins`.
  - `runtime: false` would be wrong, because `QMethod` is called at runtime.
- **Wire format.** `Encoder.command(:subnegotiation, {24, <<1>>})` produces `IAC SB 24 01 IAC SE`. The parser un-doubles `IAC IAC` in SB and, under `:truncate`, caps the SB body at `max_frame_bytes`.
- **Test support.**
  - `AlchemyCore.TestPipeline` defaults to `idle_timeout_ms: 10_000`, `negotiation_timeout_ms: 5_000`, `max_frame_bytes: 1_024` and `:truncate`.
  - `AlchemyCore.TestSession` sends `{:session_frame, conn, frame}`; `TestEchoSession` echoes frames as `{:echo, frame}`.
  - `TestProtocol.Line` decodes lines to `{:test_line, l}`.
  - `apps/alchemy_telnet` tests already use these through `in_umbrella` (T6's A1 is proven).
  - `AlchemyTelnet.TestPeer` hard-codes `[:alchemy_telnet]` as the plugin list.
- **Config and ports.**
  - `config :alchemy_runtime, :plugins, []` is committed, and `plugin_list_test.exs` asserts it.
  - In `:test` the listener binds port 0, and `:alchemy_core, :mud_port` comes from `MUD_PORT` in `.env.worktree`.
  - `DependencyGraphTest` does not forbid `:alchemy_mtts`, so S1 checks the core closure itself.
- **README.** `## Telnet socket server` → `### Baseline Telnet options` (line 155), then `## Plugins` (line 221).

### Assumptions to verify

- **A1 (Task 1).** `{:alchemy_telnet, in_umbrella: true}` compiles cleanly next to `{:alchemy_core, in_umbrella: true}`, and no test-support module names clash (all new modules use the `AlchemyMtts.` or `AlchemyCore.HookTest.` prefix). Prove it with `MIX_ENV=test mix compile --warnings-as-errors`.
- **A2 (Task 1).** Fixtures that define `flush/1` before Task 2 adds the callback must **not** mark it `@impl true`. That would warn ("behaviour does not specify such callback"). Inline fixtures in `.exs` files omit `@impl` on `flush/1` throughout.
- **A3 (Task 4).** Umbrella `mix test` runs one app at a time, so S14 never binds `MUD_PORT` together with T3's S2 or T6's S8. S14 prechecks the port and fails clearly if it is taken.

### Decision: the core hook's exact semantics

**`Alchemy.Protocol.Handler`.** Widen the callback specs without changing the existing alternatives:

```elixir
@callback negotiate(option_event(), term()) ::
            {:ok, term(), [negotiation_out()]} | {:ok, term(), [negotiation_out()], [term()]}
@callback decode(event, term()) ::
            {:frames, [term()], term()} | {:pass, term()}
            | {:pass, [term()], [negotiation_out()], term()}
@callback flush(term()) :: [term()]
@optional_callbacks output_transform: 1, flush: 1
```

The moduledoc documents each shape, including:
- `{:pass, frames, outs, state}` never claims the event;
- `flush/1` runs only on idle timeout. Client close, slow-client and transport-error stops do not call it (QA risk "`flush/1`'s one call site").

**`decode/2` dispatch (`Connection.decode/2` → `run_event/2`).** The reduce accumulates `{pre_frames, outs}` across handlers, in handler order:
- `{:pass, s}` continues with nothing added;
- `{:pass, f, o, s}` continues, appending `f` to `pre_frames` and `o` to `outs`;
- `{:frames, f, s}` halts with `pre_frames ++ f`;
- if every handler passes, the result is `pre_frames ++ default`, where `default` is `[{:line, l}]` for a line and `[]` otherwise.

`decode/2` returns `{frames, outs, state}`. `run_event/2` for a non-verb event then does three things, in order:
1. `{neg, ops} = Negotiation.emit(state.negotiation, outs)`;
2. `apply_ops/2`, so the bytes are enqueued and the Q-state has advanced;
3. `handle_frames(frames, state)`.

Both steps finish before `run_events/2` takes the next parser event from the same chunk (AC14, S15). Decode `outs` do not consult `output_transform/1`. That gate stays a negotiation-callback concern.

Rejected: applying `outs` after the frames. A session message produced by a frame would then precede the handler's own protocol reply, which is the reverse of the `negotiate/2` ordering (AC17: frames after outs).

Rejected: treating the four-tuple as a claim. That is the line-stealing bug AC16 forbids.

**`negotiate/2` dispatch (`Negotiation.call/5`).** Accept both `{:ok, state, outs}` and `{:ok, state, outs, frames}`. For the four-tuple, when `frames != []`, append the new op `{:frames, frames}` after `transform_ops`: `ops ++ out_ops ++ transform_ops ++ [{:frames, frames}]`. `call/5` keeps its arity and argument order, because T12 keeps the same signature. This covers both paths:
- `inbound/3` → `owned/6` → `call/5`. A core refusal is still inserted before the frames op by `insert_before_transform/2`, because the frames op is not a `{:send, _}`;
- `timeout/5` → `call/5`.

Update the `@type op` and the moduledoc's op list.

`Connection.apply_ops/2` gains one clause: `{:frames, frames}` → `handle_frames(frames, state) |> halt_unless_ok()`. It already runs for inbound verbs, for the negotiation-timeout clause and for `init_handlers/1`, so frames reach `handle_frame/2` in the same connection turn, after that call's outs (AC17, S18).

Rejected: returning frames from `Negotiation` as a separate tuple element. It changes the public `inbound/3` and `timeout/5` return shapes, which T12 also calls. An op keeps the ordering in one list.

**`flush/1` (idle-timeout clause).** Before `close_transport/1`:
1. For each `{module, hstate}` in handler order where `Code.ensure_loaded?(module) and function_exported?(module, :flush, 1)`, concatenate `module.flush(hstate)`.
2. If the concatenated list is non-empty, call `handle_frames(frames, state)`.
3. Whatever that returns, call `close_transport/1` and stop with `:normal`. That covers `{:ok, _}`, a `begin_close` state and an overflow `{:stop, …}`.

A handler without `flush/1` is untouched (AC18, S19b). Messages the session returns from those frames are enqueued, but they may not drain before the close. AC18 promises only session delivery.

Rejected: calling `flush/1` on every stop path. That is broader than the approved scope.

Rejected: letting `flush/1` return a new state. The connection is stopping, so state has no consumer.

**Merge risks (not resolved here; whoever merges second rebases):**
- **T16** adds a fallback clause to `Connection.encode/2`. This plan does not touch `encode/2`, but both edit `connection.ex`. Re-run T16's encode scenarios with S15–S19.
- **T12** adds `Connection.request_option/3`, `Negotiation.request/4` and a `:wantno` state, and keeps `call/5`'s signature. This plan changes `call/5`'s body, `@type op` and the moduledoc in `negotiation.ex`. A `:wantno` side must still route through `call/5`, so the four-tuple works there. Re-run T12's scenarios with S15–S19.

### Decision: `SEND` starts on the Q-method transition to `:yes`, not on the raw `WILL`

In `negotiate/2` the handler reads `before = QMethod.state(q, :him, 24)` and then applies the event through `QMethod`. It appends `{:subnegotiation, 24, <<1>>}` only when:
- the remote side moved from something other than `:yes` to `{:yes, _}` in this call;
- phase is `:probing`.

That `SEND` is ordinary negotiation output, so core enqueues it after every earlier event's frames and replies (AC3).

- On the normal and crossed paths (`:wantyes` → `:yes`), `QMethod` returns `[]`, so `SEND` is the only output.
- On the `:no` path (a `WILL` after our offer timed out or after a `WONT`), `QMethod` returns `[{:do, 24}]`. This late-`WILL` reply is the only way the handler re-sends `DO 24` (see Invariants). The cycle has already been reported, so no `SEND` follows (AC7 "never retries").
- Core swallows a duplicate `WILL 24` on a `:yes` side, so `SEND` cannot be sent twice.

Rejected: triggering on `{:will, 24}` itself. On the `:no` path it would send `SEND` before the side is settled, or twice.

Rejected: a local negotiation table. AC12 requires `QMethod`.

### Decision: later `SEND`s come from `decode/2` outs

When `decode/2` accepts an `IS` that neither repeats the last value nor reaches the bound, it returns `{:pass, [], [{:subnegotiation, 24, <<1>>}], state}`. Core emits that `SEND` before the next parser event of the same chunk. The `IS` event is not claimed. Its default frame list is `[]`, and no other handler can own option 24, because `TcpListener.validate_owners/1` rejects duplicates.

There is no `Task`, no `Connection.push/2` and no `encode/2` clause in the handler, so the draft's race between a pushed `SEND` and a closing cycle is gone. `encode/2` always returns `:pass`.

Rejected: the draft's `Task.start` → `push/2` → `encode/2` path (reviewer's Important finding). It is asynchronous, so a `SEND` could land after the cycle had closed, and it depends on every earlier handler passing an unknown term.

### Decision: the `SEND` bound is 4

`@max_sends 4` is a constant, exposed as `AlchemyMtts.Handler.max_sends/0`, and not configurable. The `WILL`-triggered `SEND` counts as the first. After the `IS` that answers the 4th `SEND`, the cycle closes with `:bound`.

Justification:
- The MTTS exchange is three distinct values (client name, terminal type, `MTTS <n>`), after which the client repeats the last one to end it. A compliant client therefore needs exactly 4 `SEND`s, so 4 is the smallest bound that never cuts a compliant cycle short, and the repeat rule (AC5a) always fires first for such a client.
- A plain RFC 1091 client that repeats its single terminal type ends at `SEND` 2.
- A client that never repeats costs at most 4 × 6 bytes out and 4 parses.

S6(b) is written against `max_sends/0`.

Rejected: 3. The bound would then be the normal end for every compliant client, which hides real misbehaviour.

Rejected: a larger or configurable bound. It adds no information under the spec and lets a hostile client hold the cycle open longer.

### Decision: capture rules, the result shape, and unsolicited `IS`

- An `SB 24` body `<<0, payload::binary>>` is an `IS`. Every other body is ignored and never advances the cycle: an empty body, `<<1, …>>` (the client sending `SEND`) and any other first byte. `SB 24 IS SE` captures the value `""`.
- **Repeat.** A payload byte-identical to the last captured one closes the cycle with `:repeat` and is **not** appended, so `raw` holds the distinct values (S6a, S11).
- **Bound.** Otherwise the payload is appended. If `sends == max_sends()`, the cycle closes with `:bound`; otherwise the next `SEND` goes out as `decode/2` outs.
- **Unsolicited `IS` / `SB 24` with no cycle in progress** (phase `:probing` or `:reported`, including option 24 still `:no`) is ignored:
  - it is not recorded and sends nothing;
  - it never crashes;
  - `decode/2` returns `{:pass, state}`.

  Rejected: starting a capture from an unsolicited `IS`. It lets a client inject values the server never asked for, and it breaks the one-cycle-per-connection rule.
- **Fields.** `raw` holds raw binaries, without UTF-8 validation (AC9c):
  - `client_name = Enum.at(raw, 0)` and `terminal_type = Enum.at(raw, 1)`; a missing entry is `nil`;
  - `flags` and `bitvector` come from `AlchemyMtts.Flags.parse(Enum.at(raw, 2))`;
  - when that third payload is missing or does not parse, `flags` is `%{}` and `bitvector` is `nil`.
- **Result.** The result is a plain map: `%{client_name, terminal_type, flags, bitvector, raw}`. `bitvector` is added beyond the AC10 keys to hold S7's preserved integer.
- **One cycle per connection.** After the frame has been reported, a later `WILL 24` is accepted (`QMethod.inbound/3`, `accept? = true`), but no new cycle starts.

### Decision: the frame is emitted exactly once, on the path that closes the cycle

Phases are `:probing → :awaiting → :reported`, or `:probing → :reported`. Each close builds the result, sets phase `:reported`, and returns `{:mtts, result}` in the **same** callback, on the path QA names:

| Close | Trigger | Return | AC / S |
|---|---|---|---|
| `:repeat` / `:bound` | `SB 24 IS` in `decode/2` | `{:pass, [{:mtts, r}], [], state}` | AC5, AC10 / S6, S11 |
| `:refused` | `{:wont, 24}` while `:probing` or `:awaiting` | `{:ok, state, outs, [{:mtts, r}]}` | AC7 / S4, S8 |
| `:timeout` | `{:timeout, 24}` while `:probing` | `{:ok, state, outs, [{:mtts, r}]}` | AC8c / S9b |
| `:quiet` | any `decode/2` event (line, command, any SB) while `:awaiting` and the deadline has passed | `{:pass, [{:mtts, r}], [], state}`; the event itself is not claimed or altered | AC8b / S9a, S12 |
| `:idle` | the idle timeout, while `:probing` or `:awaiting` | `flush/1` returns `[{:mtts, r}]` | AC8a / S9c |

**Quiet deadline.** Each `SEND` sets `deadline = System.monotonic_time(:millisecond) + quiet_ms`. `:quiet_ms` is a positive integer opt, default `5_000`, matching the committed `negotiation_timeout_ms`. The check runs first in every `decode/2` call. When the triggering event is a late `SB 24 IS`, the cycle closes on `:quiet` and that payload is not captured. The quiet piggyback may ride on a sibling's event, because it never claims the event, which AC11 allows. In S12 the frames are `[{:mtts, r}, {:sibling_sb, bin}]`.

`flush/1` returns `[]` when phase is `:reported`, so a connection whose cycle already closed reports nothing more.

When no frame is due, `decode/2` returns the plain `{:pass, state}` for every non-24 event (AC11). The four-tuple is used only to deliver its own frame or its own `SEND`.

Rejected: the draft's deferred frame on the next line (reviewer Blocking 1 and 2). It is unnecessary now that each closing path can emit frames directly.

Rejected: a handler-owned timer process. `flush/1` and core's two timers cover every AC8 case.

### Decision: the S14 live boot uses the T6 `:peer` pattern on `MUD_PORT`, and the default config is unchanged

`AlchemyMtts.TestPeer.with_live_peer(plugins, overrides, callback)` (`apps/alchemy_mtts/test/support/test_peer.ex`) is a copy of `AlchemyTelnet.TestPeer.with_live_peer/2` with the plugin list as a parameter. It does the following:
1. starts a `:peer` with the parent's code paths;
2. copies the env of `:alchemy_core`, `:alchemy_runtime`, `:logger`, `:ecto`, `:ecto_sql`, `:postgrex` and `:db_connection`;
3. deep-merges the overrides;
4. sets `:alchemy_runtime, :plugins` last;
5. runs `ensure_all_started(:alchemy_core)`;
6. always calls `:peer.stop/1`.

S14 passes `[:alchemy_mtts]` and `[{:alchemy_core, AlchemyCore.TcpListener, [port: mud_port, connection: [protocol_handlers: [:mtts]]]}]`. `mud_port` is `Application.fetch_env!(:alchemy_core, :mud_port)`, and the test asserts it equals `String.to_integer(System.fetch_env!("MUD_PORT"))`, which comes from `.env.worktree`. No port number appears in any file.

Rejected: reusing `AlchemyTelnet.TestPeer`. It hard-codes the plugin list, and editing it is out of scope.

Rejected: enabling the plugin in `config.exs`. It would break `plugin_list_test.exs` and turn a protocol plugin on by default.

### Package and interfaces

**App.** `apps/alchemy_mtts/mix.exs` is a copy of `apps/alchemy_telnet/mix.exs` with these differences:
- `app: :alchemy_mtts`;
- `env: [plugin_manifest: AlchemyMtts.Manifest]`;
- deps `[{:alchemy_core, in_umbrella: true}, {:alchemy_telnet, in_umbrella: true}]`;
- `elixirc_paths(:test) == ["lib", "test/support"]`.

It has no `mod:`. `test/test_helper.exs` matches `alchemy_telnet`'s: it calls `setup_database!([])` through `apply/3`, then `ExUnit.start()`.

**Manifest.** `AlchemyMtts.Manifest`:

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

decode(non_neg_integer) :: %{atom => boolean}   # all 12 keys; bits outside the table ignored
parse(term) :: {:ok, %{bitvector: non_neg_integer, flags: %{atom => boolean}}} | :error
```

`parse/1` accepts exactly `"MTTS "` followed by one or more ASCII digits and nothing else. It never raises.

**Handler.** `AlchemyMtts.Handler` (`@behaviour Alchemy.Protocol.Handler`):

- `options/0` returns `[24]`.
- `max_sends/0` returns `4`.
- `init(opts)` accepts:
  - `:quiet_ms`, a positive integer, default `5_000`;
  - `:notify`, a pid or `nil`.

  It returns `{:ok, state, [{:do, 24}]}` via `QMethod.request(QMethod.new(), :him, 24, :enable)`. No opt disables the offer.
- The state is `%AlchemyMtts.Handler{q, phase, raw, sends, deadline, quiet_ms, notify}`, with `phase` one of `:probing | :awaiting | :reported`.
- `negotiate/2`:

| Event | Before (`:him`, 24) | Return |
|---|---|---|
| `{:will, 24}` | `:wantyes` (normal or crossed) | `QMethod.inbound` → `:yes`. If phase is `:probing`: `{:ok, s, [SEND]}` with `sends = 1`, the deadline set and phase `:awaiting`. Otherwise `{:ok, s, []}` |
| `{:will, 24}` | `:no` | `{:ok, s, [{:do, 24}]}`; no `SEND`, because phase is `:reported` |
| `{:wont, 24}` | any | `QMethod.inbound`. While `:probing` or `:awaiting`: `{:ok, s, outs, [{:mtts, r}]}` (`:refused`); else `{:ok, s, outs}` |
| `{:timeout, 24}` | any | `QMethod.timeout(q, :him, 24)`. While `:probing`: `{:ok, s, [], [{:mtts, r}]}` (`:timeout`); else `{:ok, s, []}` |
| `{:do, 24}` / `{:dont, 24}` | — | `QMethod.inbound(…, false)` → `{:ok, s, [{:wont, 24}] or []}`. We never send our own terminal type |

- `decode/2` runs these steps in order:
  1. The quiet check: if it closes the cycle, return `{:pass, [{:mtts, r}], [], s}`.
  2. If the event is `{:subnegotiation, 24, <<0, p::binary>>}` and phase is `:awaiting`, apply the capture rules.
  3. Otherwise return `{:pass, s}`.

  It never raises on any binary.
- `flush/1` returns `[{:mtts, r}]` (`:idle`) while `:probing` or `:awaiting`, and `[]` otherwise.
- `encode/2` always returns `:pass`.
- **Notify** (when set):
  - `{:alchemy_mtts, :negotiated, event, QMethod.state(q, :him, 24)}` after each `negotiate/2`;
  - `{:alchemy_mtts, :captured, raw}` after each appended `IS`;
  - `{:alchemy_mtts, :closed, reason, result}` at each close, where `reason` is one of `:repeat | :bound | :refused | :timeout | :quiet | :idle`.

### Invariants

- Under `apps/alchemy_core/lib/**`, only `alchemy/protocol/handler.ex`, `alchemy_core/connection.ex` and `alchemy_core/connection/negotiation.ex` change. In `connection.ex`, `encode/2` and `enqueue_messages/2` are untouched. In `negotiation.ex`, `call/5` keeps its signature.
- No existing test file and no file under `apps/alchemy_core/test/support/**` changes. `apps/alchemy_telnet/**`, `config/**` and the root `mix.exs` are untouched. No hex dependencies are added.
- Every pre-existing return shape behaves exactly as before (AC15). `{:pass, f, o, s}` never claims an event (AC16).
- `alchemy_core`'s compiled `.app` closure never reaches `:alchemy_mtts` (S1).
- **`DO 24` rule.** The handler sends exactly one unsolicited `DO 24`, from `init/1`. Any later `DO 24` is only the late-`WILL` reply in the `negotiate/2` table (`{:will, 24}` while the remote side is `:no`, after a timeout or a `WONT`). Each such reply answers one inbound `WILL 24` and carries no `SEND`. Core swallows a `WILL 24` on a `:yes` side, so a peer must turn the option off (`WONT 24`, answered by core's `DONT 24`) before it can draw another. The number of re-sent `DO 24`s is therefore bounded by the peer's own `WILL`/`WONT` toggles, never by the server, and negotiation cannot loop (RFC 1143).
- Each connection runs at most one `SEND` cycle, sends at most `max_sends()` `SEND`s, and emits exactly one `{:mtts, _}` frame, unless the connection stops by a path other than the idle timeout before the cycle closes. Client close, slow-client and transport-error stops report nothing, per QA's `flush/1` scope. The frame is never emitted before the cycle closes.
- The handler never claims, alters or answers another option's event.
- `AlchemyTelnet.QMethod` is the only option-24 negotiation state.
- There is no hard-coded port. S14 reads `MUD_PORT`; everything else binds 0.

### Commands and setup

From the umbrella root:
1. `bin/setup`.
2. `set -a; . ./.env.worktree; set +a; mix test`.
3. `MIX_ENV=test mix compile --warnings-as-errors`.
4. `mix format --check-formatted`.

Postgres on `DB_PORT` is needed because booting `:alchemy_core` starts `Alchemy.Repo`.

## Waves

The plan runs in four waves:
1. Task 1 writes every failing scenario test, S1–S19 (core and plugin), and scaffolds `apps/alchemy_mtts`.
2. Task 2 implements the core hook, and Task 3 implements `AlchemyMtts.Flags`. They are independent and file-disjoint (three `apps/alchemy_core/lib` files versus `apps/alchemy_mtts/lib/alchemy_mtts/flags.ex`).
3. Task 4 implements the MTTS handler and manifest. It needs the hook from Task 2 and `Flags` from Task 3.
4. Task 5 adds the README "MTTS" subsection.

### Task 1. Scaffold `apps/alchemy_mtts` and write failing tests for S1–S19
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/handler_decode_pass_frames_test.exs, apps/alchemy_core/test/handler_decode_backward_compat_test.exs, apps/alchemy_core/test/handler_negotiate_frames_test.exs, apps/alchemy_core/test/handler_flush_on_idle_test.exs, apps/alchemy_mtts/mix.exs, apps/alchemy_mtts/.formatter.exs, apps/alchemy_mtts/test/test_helper.exs, apps/alchemy_mtts/test/support/test_peer.ex, apps/alchemy_mtts/test/support/fixtures.ex, apps/alchemy_mtts/test/support/mtts_wire.ex, apps/alchemy_mtts/test/mtts_registration_test.exs, apps/alchemy_mtts/test/mtts_offer_test.exs, apps/alchemy_mtts/test/mtts_send_cycle_test.exs, apps/alchemy_mtts/test/mtts_cycle_capture_test.exs, apps/alchemy_mtts/test/mtts_cycle_termination_test.exs, apps/alchemy_mtts/test/mtts_flag_decode_test.exs, apps/alchemy_mtts/test/mtts_degraded_wont_test.exs, apps/alchemy_mtts/test/mtts_degraded_partial_test.exs, apps/alchemy_mtts/test/mtts_malformed_payload_test.exs, apps/alchemy_mtts/test/mtts_session_frame_test.exs, apps/alchemy_mtts/test/mtts_sibling_coexistence_test.exs, apps/alchemy_mtts/test/mtts_crossed_offer_test.exs, apps/alchemy_mtts/test/mtts_live_boot_test.exs, mix.lock
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13, S14, S15, S16, S17, S18, S19

**Plugin skeleton.** Create `mix.exs`, `.formatter.exs` and `test_helper.exs` as specified. Add **no** `lib/` modules. Tests reach `AlchemyMtts.Manifest`, `AlchemyMtts.Handler` and `AlchemyMtts.Flags` only through module attributes and `apply/3`, so `MIX_ENV=test mix compile --warnings-as-errors` passes (A1) while the plugin tests fail at runtime.

Support modules:
- `AlchemyMtts.Wire` (`mtts_wire.ex`) provides `do24/0`, `will24/0`, `wont24/0`, `send24/0` (`<<255, 250, 24, 1, 255, 240>>`) and `is(payload)`, with `0xFF` doubled.
- `AlchemyMtts.TestSibling` (`fixtures.ex`) is a local copy of T6's sibling:
  - it owns option 201 and accepts `DO 201` with `WILL 201`;
  - it sends `{:sibling, :negotiated | :decoded, event}` to `opts[:notify]`;
  - `decode({:subnegotiation, 201, bin}, s)` returns `{:frames, [{:sibling_sb, bin}], s}`.
- `AlchemyMtts.TestPeer` (`test_peer.ex`), as in the S14 decision.

**Core tests.** Add four new files under `apps/alchemy_core/test/`. Each defines its fixture handlers inline as `AlchemyCore.HookTest.*` modules and edits no existing file (A2: no `@impl` on `flush/1`). Use `AlchemyCore.TestPipeline` `:test_transport` with `session: {AlchemyCore.TestSession, notify: self()}` unless stated. S15, S16, S18 and S19a fail against current core: the new shapes raise a `CaseClauseError` or `MatchError` in the connection, or `flush/1` is never called. **S17 is a characterisation test and is green before and after.** Write its expected bytes and frames by running it against the current core in this task.

**Plugin tests.** Use `AlchemyCore.TestPipeline` `:test_transport` with `session: {AlchemyCore.TestSession, notify: self()}` unless stated. Every connection test first receives `IAC DO 24`.

| Id | Assertions |
|---|---|
| S1 | `AlchemyMtts.Manifest.manifest()` has `id: :mtts`, a binary `version`, `contract_version == Alchemy.Plugin.contract_version()` and `requires == []`. `PluginLoader.load([:alchemy_mtts])` returns `{:ok, snap}` with `snap.ids == [:mtts]` and exactly one `:protocol_handlers` registration: `key: :mtts`, `owner: :mtts`, `module: AlchemyMtts.Handler`, `options() == [24]`. Walk the transitive `:applications` closure of `ebin/alchemy_core.app`, as T6's S1 does, and assert `:alchemy_mtts` is absent. |
| S2 | Handlers `[AlchemyMtts.Handler]`, and separately `[{AlchemyMtts.Handler, quiet_ms: 100, notify: self()}]`. The first bytes received are exactly `IAC DO 24`, and nothing else arrives within 200 ms. `Connection.info(conn).options[24].remote == :wantyes`. |
| S3 | Use `TestEchoSession` and handlers `[{AlchemyMtts.Handler, notify: self()}, {AlchemyCore.TestProtocol.Line, notify: nil}]`. In one chunk, send `"hello\r\n" <> IAC WILL 24`. The byte stream is exactly `do24() <> "<<hello>>\r\n" <> send24()`, with nothing more for 200 ms. Assert `{:alchemy_mtts, :negotiated, {:will, 24}, {:yes, :empty}}`. |
| S4 | Send `IAC WONT 24`. No bytes for 300 ms, and `options[24].remote == :no`. |
| S5 | Send `WILL 24` → `send24()`. Then `is("Mudlet")` → `send24()` and `{:alchemy_mtts, :captured, ["Mudlet"]}`. Then `is("XTERM-256COLOR")` → `send24()` and captured with 2 entries. Then `is("MTTS 13")` → `send24()` (the 4th) and captured with 3 entries. No `{:mtts, _}` frame yet. Also send `"x\r\n" <> is("…")` in one chunk mid-cycle and assert the `SEND` arrives and `{:line, "x"}` is still delivered. |
| S6 | (a) Continue S5's sequence with `is("MTTS 13")` again: no bytes for 300 ms, `{:alchemy_mtts, :closed, :repeat, %{raw: [3 distinct]}}`, and 4 `SEND`s in total. (b) Fresh connection: answer each `SEND` with a distinct `"v1"`, `"v2"`, …. Exactly `max_sends()` `SEND`s arrive, and nothing follows the last `IS`. Send `is("v5")`: still no bytes. Assert `{:alchemy_mtts, :closed, :bound, %{raw: raw}}` with `length(raw) == max_sends()` and `"v5"` absent. |
| S7 | Pure tests on `AlchemyMtts.Flags`. Each of the 12 table bits decodes to exactly one `true`. `decode(0)` is all `false`, `decode(4095)` is all `true`, `decode(4097) == decode(1)`, and every result has exactly 12 keys. `parse("MTTS 4097") == {:ok, %{bitvector: 4097, flags: decode(1)}}`. `parse/1` returns `:error` for `"MTTS"`, `"MTTS "`, `"MTTS x1"`, `"MTTS -1"`, `"MTTS 1 "`, `"mtts 1"`, `nil` and `<<255, 0>>`. |
| S8 | Send `IAC WONT 24` and **nothing else**. Within 500 ms, receive `{:session_frame, _, {:mtts, %{client_name: nil, terminal_type: nil, flags: %{}, bitvector: nil, raw: []}}}` and `{:alchemy_mtts, :closed, :refused, _}`. There are no wire bytes besides `DO 24`. Then `"look\r\n"` yields only `{:line, "look"}`, so there is no second `{:mtts, _}`, and the connection is alive. |
| S9 | (a) Use `quiet_ms: 100` and handlers `[{AlchemyMtts.Handler, notify: self()}, {AlchemyCore.TestProtocol.Line, notify: nil}]`. Send `WILL 24` → `SEND`, then `is("Mudlet")` → `SEND`. Wait 250 ms, then send `"look\r\n"`. The session receives `{:mtts, %{client_name: "Mudlet", terminal_type: nil, flags: %{}, raw: ["Mudlet"]}}` and then `{:test_line, "look"}`, so Line still claimed its line, with `:closed, :quiet`. A late `is("xterm")` draws no bytes and no second frame. (b) Use `negotiation_timeout_ms: 100` and send nothing. Within 500 ms, receive the all-`nil` frame and `:closed, :timeout`, with no input sent. Then `IAC WILL 24` draws exactly `IAC DO 24` and no `SEND` within 300 ms. (c) Use `idle_timeout_ms: 300`. After `WILL 24`, `SEND` and `is("Mudlet")`, send nothing. Monitor the connection: `{:session_frame, _, {:mtts, %{client_name: "Mudlet", raw: ["Mudlet"]}}}` arrives **before** `{:DOWN, _, :process, conn, :normal}`, with `:closed, :idle`. |
| S10 | Each case runs on a fresh connection. (a) `"Mudlet"`, `"xterm"`, `"MTTS notanumber"`, repeat: `flags: %{}`, `bitvector: nil`, `client_name: "Mudlet"`. (b) `is("")` first is captured as `""` and draws a `SEND`. While awaiting, `IAC SB 24 IAC SE` and `IAC SB 24 1 IAC SE` are ignored: no `SEND`, nothing in `raw`. (c) `is(<<0xC3, 0x28, 0xFF, 0x80>>)`: `raw` and `client_name` hold exactly those bytes. (d) `max_frame_bytes: 1_024`: a 4 KiB `"a"` `IS` is captured with `byte_size == 1_023`. Then `"xterm"`, `"MTTS 1"` and a repeat close the cycle with `:repeat` and the frame. (e) `is("early")` before `WILL 24`: no bytes, no `captured`, no crash. `is("late")` after the frame: no bytes and no second frame. In every case the connection stays alive and later lines round-trip. |
| S11 | Run the happy path: `"Mudlet"`, `"XTERM-256COLOR"`, `"MTTS 13"`, then a repeat. Assert `refute_received {:session_frame, _, {:mtts, _}}` before the repeat. After it, receive exactly one frame: `client_name: "Mudlet"`, `terminal_type: "XTERM-256COLOR"`, `bitvector: 13`, `flags == Flags.decode(13)` and `raw` with the three values. A following `"look\r\n"` gives only `{:line, "look"}`. |
| S12 | Handlers `[{AlchemyMtts.Handler, quiet_ms: 100, notify: self()}, {AlchemyMtts.TestSibling, notify: self()}]`, with MTTS first. (a) Interleave `WILL 24`, `IAC DO 201` (→ `IAC WILL 201` and the sibling's notify), `is("Mudlet")`, and `IAC SB 201 "a" IAC IAC "b" IAC SE` (→ `{:sibling_sb, <<"a", 255, "b">>}`), then finish the cycle. Both frames arrive intact. There is no `{:alchemy_mtts, :negotiated, {_, 201}, _}`, and the sibling never sees a verb for 24. `options[201].local == :yes` and `options[24].remote == :yes`. (b) After `WILL 24` and `is("Mudlet")`, wait 250 ms, then send **one chunk** `IAC SB 201 "z" IAC SE <> IAC DO 201`. The session receives exactly `{:mtts, …}` then `{:sibling_sb, "z"}`, so the sibling still claimed its event. The wire gets `IAC WILL 201` and no `SEND`. |
| S13 | Before reading, send one chunk `IAC WILL 24 <> IAC WILL 24`. The total wire output is exactly `do24() <> send24()` within 500 ms. There is exactly one `{:alchemy_mtts, :negotiated, {:will, 24}, {:yes, :empty}}`. Complete the cycle and assert the frame. `:beam_lib.chunks` imports for `AlchemyMtts.Handler` include `{AlchemyTelnet.QMethod, :inbound, 3}` and `{AlchemyTelnet.QMethod, :request, 4}`. |
| S14 | `async: false`, `@moduletag :live_boot`. Read `mud_port`, assert it equals the env value, and precheck that it is free by binding and releasing it. Run `with_live_peer([:alchemy_mtts], [{:alchemy_core, AlchemyCore.TcpListener, [port: mud_port, connection: [protocol_handlers: [:mtts]]]}], cb)` and assert `{:ok, _}`. Over `:gen_tcp` to `127.0.0.1:mud_port`: `DO 24` ← ; `WILL 24` → `SEND` ← ; `is("Mudlet")` → `SEND` ; `is("xterm")` → `SEND` ; `is("MTTS 13")` → `SEND` ; `is("MTTS 13")` → no bytes for 300 ms. |
| S15 | `handler_decode_pass_frames_test.exs`, `describe "pass with frames and outs"`. `HookTest.PassOuts.decode({:line, _}, s)` returns `{:pass, [{:probe_a, 1}], [{:will, 210}], s}`. `HookTest.Owner210` owns 210, passes every decode, and its `negotiate/2` returns `{:ok, s, []}` and notifies `{:owner210, event}`. Send one chunk `"hi\r\n" <> IAC DO 210`. Session frames are exactly `{:probe_a, 1}` then `{:line, "hi"}`. The wire is exactly `IAC WILL 210`: the outs were applied first, so the `DO 210` completed `:wantyes` instead of drawing a refusal. `options[210].local == :yes`, and `{:owner210, {:do, 210}}` is received. |
| S16 | Same file, `describe "pass never claims"`. (a) Handlers `[PassTag(:first), ClaimTag(:second), Spy]`, where `PassTag` returns `{:pass, [{:tag, :first}], [], s}`, `ClaimTag` returns `{:frames, [{:tag, :second}], s}`, and `Spy` notifies whenever it is called. A line gives frames exactly `[{:tag, :first}, {:tag, :second}]`, and `Spy` is never called. (b) Handlers `[PassTag(:first), PlainPass, PlainPass]`: frames exactly `[{:tag, :first}, {:line, l}]`. (c) Handlers `[PassTag(:a), PassTag(:b)]`: `[{:tag, :a}, {:tag, :b}, {:line, l}]`, in handler order. |
| S17 | `handler_decode_backward_compat_test.exs`. A handler that only returns the old shapes (`{:frames, …}`, `{:pass, s}`, `{:ok, s, outs}`), together with `TestProtocol.Line`, is driven through four cases: split-write reassembly one byte per write, `"x" 255 255 "y\r\n"`, a 4 KiB SB under `:truncate`, and `IAC DO 99` / `IAC WILL 99` refusals. Assert exact wire bytes and frames captured against current core. The test passes in Task 1 and must stay unchanged and green after Task 2. |
| S18 | `handler_negotiate_frames_test.exs`. (a) Use `TestEchoSession`. `HookTest.Close211` owns 211 and returns `{:ok, s, [{:wont, 211}], [{:tag, :verb_close}]}` for `{:do, 211}`; its `encode({:echo, {:tag, t}}, s)` returns `"<#{t}>"`. Send `IAC DO 211`. The wire is exactly `IAC WONT 211 <> "<verb_close>"`, so the frame came after the outs in the same turn, with no further input. (b) Use `negotiation_timeout_ms: 100`. `HookTest.Offer211` offers `{:will, 211}` from `init/1` and returns `{:ok, s, [], [{:tag, :timer_close}]}` for `{:timeout, 211}`. Send nothing. Receive `{:session_frame, _, {:tag, :timer_close}}` within 500 ms. |
| S19 | `handler_flush_on_idle_test.exs`. (a) Use `idle_timeout_ms: 200`. `HookTest.Flusher.flush(_s)` returns `[{:tag, :flushed}]`, with no `@impl`. Monitor the connection: `{:session_frame, _, {:tag, :flushed}}` arrives before `{:DOWN, …, :normal}`, and `TestPipeline.await_closed/2` succeeds. (b) Use `idle_timeout_ms: 200` with `TestProtocol.Line` only, which has no `flush/1`. The connection gets `{:DOWN, …, :normal}` with no session frame and no error log (`capture_log` is empty of errors). |

Finish with `MIX_ENV=test mix compile --warnings-as-errors` passing, S17 green, and every other new test failing for the missing modules or the missing hook, not for a typo. Commit `mix.lock` only if Mix changed it.

### Task 2. Implement the additive core handler hook
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy/protocol/handler.ex, apps/alchemy_core/lib/alchemy_core/connection.ex, apps/alchemy_core/lib/alchemy_core/connection/negotiation.ex
**Covers:** S15, S16, S17, S18, S19

Implement "Decision: the core hook's exact semantics":
- **`handler.ex`:** widen the `negotiate/2` and `decode/2` specs, add `@callback flush(term()) :: [term()]` to `@optional_callbacks`, and document each shape.
- **`connection.ex`:**
  - `decode/2` accumulates pre-frames and outs and never halts on the four-tuple;
  - `run_event/2` for a non-verb event does emit → `apply_ops` → `handle_frames`;
  - `apply_ops/2` gains a `{:frames, frames}` clause;
  - the idle-timeout clause calls `flush/1` on the handlers that export it, delivers the frames, then closes and stops `:normal`.
  - Do **not** touch `encode/2` or `enqueue_messages/2`; T16 edits that area.
- **`negotiation.ex`:**
  - `call/5` accepts both return shapes and appends `{:frames, frames}` after `transform_ops` when non-empty, keeping its signature for T12;
  - update `@type op` and the moduledoc.

Change no other file, and do not edit any test. Gate: S15–S19 green, and the whole `alchemy_core` and `alchemy_telnet` suites green with zero test edits (AC15). Run `set -a; . ./.env.worktree; set +a; mix test`, `MIX_ENV=test mix compile --warnings-as-errors` and `mix format --check-formatted`.

### Task 3. Implement the MTTS bitvector decoder
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_mtts/lib/alchemy_mtts/flags.ex
**Covers:** S7

Implement `AlchemyMtts.Flags` as specified:
- `@table` holds the AC6 table, with the documented atoms;
- `decode/1` always returns all 12 keys;
- `parse/1` accepts only `"MTTS " <> digits` and never raises.

The `@moduledoc` lists the table and links the MTTS spec. `mtts_flag_decode_test.exs` must be green. Do not edit tests.

### Task 4. Implement the MTTS handler and manifest
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2, 3
**Files:** apps/alchemy_mtts/lib/alchemy_mtts/handler.ex, apps/alchemy_mtts/lib/alchemy_mtts/manifest.ex
**Covers:** S1, S2, S3, S4, S5, S6, S8, S9, S10, S11, S12, S13, S14

Implement `AlchemyMtts.Manifest` and `AlchemyMtts.Handler` per "Package and interfaces" and the decisions:
- the offer is made through `QMethod`;
- the first `SEND` goes out on the `:yes` transition;
- later `SEND`s are `decode/2` outs in the four-tuple;
- `@max_sends 4`, with the capture rules;
- the quiet check runs first in `decode/2`;
- each close emits its frame on the path in the close table, including `flush/1`;
- unsolicited `IS` is ignored, and one cycle runs per connection;
- the notify messages are exactly as specified.

Return plain `{:pass, state}` whenever there is no frame and no `SEND`. Define `flush/1` with `@impl true`. The `@moduledoc` covers the opts, the frame shape, the close paths and why the bound is 4.

Change nothing under `apps/alchemy_core`, `apps/alchemy_telnet` or `config`, and do not edit tests. Gate: the full `mix test` green (S1–S19 and every existing test), `--warnings-as-errors` and format. A failing S3, S6, S9 or S13 is a handler bug, not a reason to loosen the test.

### Task 5. Document the MTTS plugin
**Role:** tech-writer
**Tier:** pool
**Wave:** 4
**Depends on:** 2, 3, 4
**Files:** README.md
**Covers:** S1, S6, S7, S8, S9, S11, S14

Add one `### MTTS` subsection under `## Telnet socket server`, after `### Baseline Telnet options` and before `## Plugins`. Add **only** that block and edit no surrounding text. T10, T12 and T16 add sibling subsections in parallel, so keep it self-contained. Cover:
- the `apps/alchemy_mtts` app, plugin ID `:mtts` and key `:mtts`, and that it uses `AlchemyTelnet.QMethod` without needing `:alchemy_telnet` in the plugin list;
- enabling it: add `:alchemy_mtts` to `config :alchemy_runtime, :plugins` and `:mtts` to `connection: [protocol_handlers: [...]]`. It is off by default;
- the wire exchange (`DO 24`, `WILL 24`, up to 4 `SEND`s, the end on a repeat) and why the bound is 4;
- the `{:mtts, %{client_name, terminal_type, flags, bitvector, raw}}` frame and the flag table;
- the `:quiet_ms` and `:notify` opts;
- when the frame arrives: on a repeat or the bound; at once on `WONT` or an unanswered offer; with the next inbound event after the quiet window, without taking that event from other handlers; or at idle timeout through `flush/1`. It is not reported if the client disconnects first.

Mention the hook only as far as MTTS uses it; the core contract is documented in `Alchemy.Protocol.Handler`'s moduledoc (Task 2). Do not touch code or tests.

## Risks

- **Core contract regression.** A dispatch error in the new shapes, such as claiming on the four-tuple or applying outs after the next event, would silently reorder frames or replies for every handler. S15–S17 are load-bearing. A failure there is a core bug, not a reason to loosen the test.
- **Merge with T16 (`connection.ex`).** T16 adds an `encode/2` fallback; this plan edits `decode/2`, `run_event/2`, `apply_ops/2` and the idle clause in the same file. Whoever merges second rebases and re-runs both sets of scenarios.
- **Merge with T12 (`negotiation.ex`, `connection.ex`).** T12 adds `Negotiation.request/4`, a `:wantno` state and `Connection.request_option/3`, and keeps `call/5`'s signature. This plan changes `call/5`'s body, `@type op` and `apply_ops/2`. If T12 adds a path that calls `module.negotiate/2` outside `call/5`, that path must also accept the four-tuple. Whoever merges second rebases and re-runs both sets of scenarios.
- **Lost frame on a non-idle stop.** `flush/1` runs only on idle timeout. A client that disconnects, overflows or errors mid-cycle gets no `{:mtts, _}` frame. That is in scope as approved (QA risk "`flush/1`'s one call site").
- **Flush output may not drain.** Messages a session returns from a flushed frame are enqueued just before the transport closes, so they may never reach the client. AC18 promises only session delivery.
- **Late answers.** An `IS` after `quiet_ms` (default 5 s) is dropped, and a `WILL 24` after the offer timer does not restart the cycle. Both are deliberate, under AC5 and AC7.
- **Wrap-around clients** end by the bound with `raw` of length 4. This is a QA-plan scope limit.
- **Port contention (A3).** S14 binds `MUD_PORT`, as do T3's S2 and T6's S8. Its precheck makes contention fail loudly rather than flake.

## Unresolved

- Whether `flush/1` should also run on client close, slow-client or transport-error stops. It is scoped to idle timeout as approved, and widening it is a later core decision.
- Whether the `alchemy` release should include `:alchemy_mtts` and enable it by default. That is a product decision, deliberately left out.
