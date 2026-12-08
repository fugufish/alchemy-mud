# Plan: Protocol plugin: MCCP
**Status:** Draft
**Task:** T8 Protocol plugin: MCCP (#8)
**PRD:** GitHub issue #8@4fadaf8

## Global constraints

Source of truth: approved `qa-plan.md` @ `2fafc4e` (AC1–AC9, S1–S9). There is no architecture doc or UX doc. Every scenario is automated, and none is user-facing. No UX document, seed data, sign-off accounts, flags, or `.maestro/signoff/*.local.json` are needed. The repository's idempotent `bin/setup` is the only setup step. It provisions local Postgres from `.env.worktree`. MCCP has no migrations and no accounts.

**Scope.** Add a new umbrella app, `apps/alchemy_mccp`. It is a T2 plugin that registers one `:protocol_handlers` handler owning MCCP2 (COMPRESS2, option 86). The handler negotiates with `AlchemyTelnet.QMethod` from the existing `alchemy_telnet` app. Outbound bytes after the start marker go through one zlib deflate stream per activation. Do not modify `apps/alchemy_telnet`.

**Core finish hook (AC5).** The one core change is how an active output transform ends. Today `OutputQueue.set_transform/2` replaces the `{module, state}` tuple and does not call the old module, and a `DONT` on a `:yes` side enqueues `IAC WONT` under the transform that is still installed. MCCP needs the opposite order: finish the zlib stream, write that trailer unchanged, clear the transform, then write later bytes raw. The hook is an optional `finish/1` on `Alchemy.Protocol.Transform`. `Alchemy.Protocol.Handler` gains no callback. `handler.ex` stays as it is.

Out of scope:

- MCCP1 (option 85) and MCCP3 (option 87). The handler's `options/0` is `[86]` only. Core's existing unowned-option path refuses them. No `IAC SB 85` sequence is ever sent;
- inbound decompression. Client bytes stay on `AlchemyCore.Telnet.Parser`;
- a server API that stops compression without a client `DONT 86` or a connection close;
- any change under `apps/alchemy_telnet/**`, `config/**`, or the root `mix.exs` releases;
- turning the plugin on by default.

### Verified project facts

Checked on this worktree at `2fafc4e`. These describe the current code. They are not proposals.

- `Alchemy.Protocol.Handler` has no terminate callback. The optional callback is `output_transform/1`, returning `nil` or `{module, term}`. `Alchemy.Protocol.Transform` has one callback, `transform/2`.
- `Connection.init_handlers/1` (`connection.ex`) calls `Negotiation.emit/2` for `init/1` output and does not call `output_transform/1`. An initial `WILL 86` is therefore raw, and a zlib stream opened inside `init/1` would not be installed.
- `Negotiation.call/5` builds `ops ++ out_ops ++ transform_ops`. `gate/4` appends `{:transform, active}` only when `output_transform/1` returns a module and `transform_owner` is not already that handler. While `transform_owner == index`, a later `output_transform/1` return is discarded, including a new state. Returning `nil` while this handler is the owner appends `{:transform, nil}` and clears `transform_owner`.
- `Connection.apply_ops/2` enqueues every `{:send, bytes}` through `OutputQueue.push/2` before it applies a later `{:transform, _}` in the same list. `push/2` runs `module.transform/2` when a transform is set. `set_transform/2` only stores the new tuple.
- On `DO`/`WILL` for an owned option already `:yes`, `Negotiation.inbound/3` returns no ops and does not call the handler. On `DONT`/`WONT` for an owned `:yes` side, `owned/6` sets that side to `:no` and calls the handler with the negative reply already in the op list, so the reply is ahead of `{:transform, nil}`. `emit_one/2` then drops a second negative verb because the side is already `:no`.
- Unowned positive verbs (`:error` in `owners`) send one `WONT` (a `DO`) or one `DONT` (a `WILL`) on every request. Unowned negative verbs send nothing and record no state. Options 85 and 87 are unowned today.
- `Encoder.command(:subnegotiation, {86, <<>>})` is the iodata `[<<255, 250, 86>>, <<>>, <<255, 240>>]`, which is `<<255, 250, 86, 255, 240>>`. Empty payload is not IAC-escaped. That is `IAC SB 86 IAC SE`.
- `Encoder.escape/1` runs in `Connection.encode/2` before `OutputQueue.push/2`. A transform sees NVT bytes. Nothing escapes the transform's output, so a compressed `0xFF` stays one byte.
- On this machine (OTP 29.1.3) `:zlib.open/0` returns a reference, not a port. The reference is bound to the process that opened it; another process gets `:not_on_controlling_process`. `:zlib.deflate(z, data, :sync)` is incrementally inflatable. `:zlib.inflateEnd/1` on those bytes alone raises `:data_error`. `:zlib.deflate(z, [], :finish)` after the sync chunks supplies the trailer that makes `inflateEnd` return `:ok`. `:zlib.deflateEnd/1` before that trailer also raises `:data_error`. A second `:zlib.close/1` raises `:not_initialized`. `deflateInit/1` is the zlib wrapper (RFC 1950); the first compressed byte is `120`.
- `PluginLoader.load/1` reads `:plugin_manifest` from each configured app. The committed plugin list is `[]`. `AlchemyCore.TcpListener` resolves `:protocol_handlers` keys through `PluginRegistry`. The listener session in committed config is `AlchemyCore.Session.Noop`.
- In `:test`, `config/runtime.exs` binds the application listener to port `0` and sets `:alchemy_core, :mud_port` from `MUD_PORT`. `MUD_PORT` and `DB_PORT` are required and come from `.env.worktree`. Never hard-code a port.
- `AlchemyCore.DependencyGraphTest` forbids `:alchemy_web`, `:alchemy_runtime`, `:phoenix`, and the `alchemy_protocol_*` prefix. It does not mention `:alchemy_mccp`. S1 checks the plugin side, the same way T6 checks `:alchemy_telnet`.
- `apps/alchemy_core/mix.exs` does not depend on protocol plugins. `apps/alchemy_telnet/mix.exs` depends on `{:alchemy_core, in_umbrella: true}` only.
- `README.md` ends `## Telnet socket server` with `### End of Record (EOR)`, then `## Plugins`. Sessions T9 (MTTS) and T12 (ECHO) edit `connection.ex`, `connection/negotiation.ex`, and `alchemy/protocol/handler.ex`, and each appends its own README subsection. Those edits are not in this worktree.

### Assumptions to verify (Task 1)

- **A1.** An `in_umbrella` dependency compiles in the parent's `MIX_ENV`, so `AlchemyCore.TestPipeline` and `AlchemyTelnet.QMethod` are on the code path when `apps/alchemy_mccp` tests run. Task 1 proves it with `MIX_ENV=test mix compile --warnings-as-errors` and a test that calls both.
- **A2.** Umbrella `mix test` runs one app at a time, so S8 and any core test that binds `MUD_PORT` do not listen together. S8 still prechecks that the port is free and fails with a clear message when it is not.

### Decision: the start marker is a negotiation subnegotiation, emitted before the transform op

On the `DO 86` that moves `:us` to `{:yes, _}`, the handler returns `{:subnegotiation, 86, <<>>}` from `negotiate/2`. `Negotiation.emit/2` turns that into `{:send, <<255, 250, 86, 255, 240>>}`. `call/5` places that send in `out_ops`, ahead of `gate/4`'s `{:transform, _}`. `apply_ops/2` therefore pushes the marker while the queue transform is still `nil`, then installs the deflate transform. The next `OutputQueue.push/2` is the first compressed byte.

When the `DO` confirms our `WILL` (`:wantyes`), the handler returns the marker and no second `WILL`. `QMethod.inbound/3` from `{:wantyes, :empty}` returns `[]`. When the client `DO` arrives with `:us` still `:no` (`offer: false`), the handler returns `{:will, 86}` from `QMethod` and then the marker. `emit_one/2` sends the `WILL` because the side is `:requested`. Both sends stay ahead of the transform op.

`init/1` offers `WILL 86` and does not open a zlib stream. `init_handlers/1` never consults `output_transform/1`, so the offer cannot turn compression on.

Rejected: prefixing the marker inside `transform/2`. The first transformed push would compress the marker together with the following payload, and `gate/4` would already have installed the stream.

Rejected: a core change that special-cases option 86. The existing send-then-transform order already places this marker correctly. S15 (`connection_negotiation_test.exs`) is that order.

### Decision: the zlib stream lives in the queue's transform state, and core finishes it

`output_transform/1` returns `{AlchemyMccp.Deflate, %{z: z}}` once, when negotiation has just reached `:yes` and the handler has opened `z` with `:zlib.open/0` and `:zlib.deflateInit/1` on the connection process. `gate/4` stores that tuple as `OutputQueue`'s transform. Later `transform/2` calls see the same reference because the queue keeps the state `transform/2` returns. The zlib stream is mutable; the map stays `%{z: z}`.

The handler also holds `z` so a later `output_transform/1` returns the same reference instead of opening another one. `gate/4` discards that later return while this handler remains `transform_owner`. Opening a fresh stream on every `output_transform/1` call would leak the discarded reference. The handler sets its own field to `nil` when compression ends and does not call `:zlib.close/1`. The copy inside the queue is the one `finish/1` closes.

`AlchemyMccp.Deflate` is the only module that touches the stream:

- `transform(iodata, %{z: z})` calls `:zlib.deflate(z, iodata, :sync)` and returns `{compressed, %{z: z}}`. Empty iodata returns `{[], state}` and does not call deflate.
- `finish(%{z: nil} = state)` returns `{[], state}`.
- `finish(%{z: z})` calls `:zlib.deflate(z, [], :finish)`, then `:zlib.deflateEnd(z)`, then `:zlib.close(z)`, and returns `{trailer, %{z: nil}}`.

Core calls `finish/1` at most once for an installed state, and only from the connection process. The plugin's clause on `%{z: nil}` makes a second call with the terminal state a no-op, which is what "close exactly once" means for a repeated teardown. A second `:zlib.close/1` on the same reference raises `:not_initialized`.

Rejected: keeping the stream only in the handler and finishing it from `negotiate/2`. The queue would still deflate the `WONT` with the old state, and the trailer returned from `negotiate/2` has no raw-byte channel. Negotiation outs are verbs and subnegotiations.

Rejected: a process dictionary or `Agent` shared by the handler and the transform. It would hide the stream from `OutputQueue` and still depend on `transform/2` seeing the `WONT` bytes before `set_transform/2` drops the state.

Rejected: a new `Alchemy.Protocol.Handler` teardown callback. The stream is not in the handler state that such a callback would receive after `gate/4` has copied it, and T9/T12 are already editing `handler.ex`.

### Decision: `DONT 86` finishes the stream, then the `WONT` is raw; a later `DO 86` may start a new stream

Wire order after a `DONT 86` that arrives while local option 86 is `:yes` and the deflate transform is installed:

1. `finish/1` trailer, written with the transform already cleared, so the bytes are not deflated again.
2. One raw `IAC WONT 86` (`<<255, 252, 86>>`).
3. Every later push, raw, until a new acceptance.

No `WILL 86` is sent as part of that `DONT`. A duplicate `DONT` while local is `:no` is silence. A `DONT` that refuses a still-pending `WILL` (`:wantyes`) is silence, opens no stream, and writes no trailer.

A later client `DO 86` while local is `:no` is a new request, not an unsolicited re-offer. The handler accepts it: one `WILL 86`, one new raw `IAC SB 86 IAC SE`, and one new zlib stream. Bytes after the new marker inflate to the new plaintext only. The server does not send `WILL 86` by itself after a refusal, a timeout, or a `DONT`.

`WILL 86` from the client is the remote side. `accept?` is `false`. Each such `WILL` gets one `DONT 86`, and `:him` stays `:no`. `WONT 86` while `:him` is `:no` is silence. MCCP2 never compresses inbound data, so the remote side is never enabled.

While the stream is active, negotiation for other options is compressed, matching the MCCP rule that telnet inside the stream is compressed. The disabling `WONT 86` is the exception, because it is the byte that follows `Z_FINISH`.

Rejected: leaving the `WONT` inside the compressed stream and finishing afterwards. The client would see the `WONT` only after inflate, and the plan's stop rule is finish, then raw.

Rejected: refusing a later `DO 86` for the rest of the connection. RFC 1143 allows a new request from `:no`, and MCCP allows a new `IAC SB COMPRESS2 IAC SE` after a finished stream once the option is agreed again. The ban is on an unsolicited `WILL`.

### Decision: options 85 and 87 stay unowned and core refuses them statelessly

The MCCP handler does not list 85 or 87. No other handler in this task lists them. `Negotiation.inbound/3` therefore takes the `:error` branch: every `DO 85` and every `DO 87` sends `WONT` for that option, every `WILL 85` and every `WILL 87` sends `DONT` for that option, and `DONT`/`WONT` for either option send nothing. `Connection.info/1`'s option map never gains a key `85` or `87`.

While MCCP2 is active those refusal bytes are inside the zlib stream, like any other telnet reply. The test inflates them. Before activation they are raw. The plugin does not pattern-match options 85 or 87 in `negotiate/2`; core never delivers an unowned verb to a handler.

Rejected: owning 85 or 87 in order to answer `WONT`/`DONT` from the plugin. That would make the refusal stateful and would add the invalid MCCP1 subnegotiation to the codebase.

### Core changes and merge risk

T9 and T12 edit `connection.ex`, `connection/negotiation.ex`, and `alchemy/protocol/handler.ex`. This task does not edit `handler.ex`. It does edit the other two files, plus two files those sessions are not described as editing.

| File | Functions | Why |
|---|---|---|
| `alchemy/protocol/transform.ex` | behaviour callback `finish/1` | Optional. `@optional_callbacks finish: 1`. Existing `Bracket` stays valid. |
| `connection/output_queue.ex` | `set_transform/2`; new `release_transform/1` | `set_transform/2` finishes the outgoing module when it exports `finish/1`, pushes that trailer with the transform cleared, then stores the new transform. Return becomes `{:ok, t()} \| {:overflow, t()}`. `release_transform/1` calls `finish/1` and drops the trailer. |
| `connection/negotiation.ex` | `owned/6` negative `:yes` arm only; new `place_negative_reply/2` | The negative reply stays first unless this same call produced `{:transform, nil}`. Then the clear is first and the reply follows it. Positive verbs, timeouts, unowned refusals, and `gate/4` stay as they are. |
| `connection.ex` | `apply_ops/2` transform clause; `close_transport/1`; `terminate/2`; the stop tuples that call `close_transport/1` | `apply_ops/2` handles the new `set_transform/2` return. `close_transport/1` calls `set_transform(queue, nil)` so a local close writes the trailer before `adapter.close/1`, and it returns the updated state. `handle_info/2` for the idle timeout, the oversize `:disconnect` arm of `transport_event/2`, the overflow arm of `enqueue/2`, and `maybe_finish_close/1` pass that state into `{:stop, _, state}`. `terminate/2` calls `release_transform/1` so a peer `:closed`, a transport `:error`, or the transport `:DOWN` still closes zlib when `close_transport/1` did not run. |

`place_negative_reply/2`:

```elixir
defp place_negative_reply(ops, reply) do
  case Enum.split_with(ops, &match?({:transform, nil}, &1)) do
    {[], _} -> [reply | ops]
    {clears, rest} -> clears ++ [reply | rest]
  end
end
```

With no `{:transform, nil}` in `ops`, the result is `[reply | ops]`, which is the list `owned/6` builds today. `AlchemyCore.TestProtocol.Gated` keeps `output_transform/1` returning the bracket transform after any non-`DO` event, so a `DONT` on option 231 does not clear the transform and S15 does not move. MCCP's `DONT` returns `nil` from `output_transform/1`, so the clear is present and the `WONT` follows it.

A local close writes the trailer only when `OutputQueue` can flush. `maybe_finish_close/1` waits until `idle?/1`, so the session-stop path used by S5 flushes the trailer before `adapter.close/1`. If a write is already in flight, `push/2` leaves the trailer in `pending` and the socket close can drop it; `finish/1` has still run. Do not add a second in-flight write on that path. Peer close does not send a trailer. The bytes already sync-flushed remain a valid inflate prefix, and `inflateEnd` raises `:data_error` until a trailer is present. That is the peer-close assertion.

### Package and interfaces

**App.** `apps/alchemy_mccp/mix.exs` follows `apps/alchemy_eor/mix.exs`:

- `app: :alchemy_mccp`;
- `elixirc_paths(:test) == ["lib", "test/support"]`;
- `env: [plugin_manifest: AlchemyMccp.Manifest]`;
- deps are `{:alchemy_core, in_umbrella: true}` and `{:alchemy_telnet, in_umbrella: true}`.

No `mod:` and no processes. The root `mix.exs` is unchanged. `.formatter.exs` matches telnet (`import_deps: [:alchemy_core]`). `test/test_helper.exs` calls `Alchemy.TestSupport.setup_database!/1` through `apply/3` with `[]`. Booting core still needs Postgres on `DB_PORT`.

**Manifest.** `AlchemyMccp.Manifest` (`@behaviour Alchemy.Plugin`):

```elixir
%Alchemy.Plugin.Manifest{
  id: :mccp,
  version: "0.1.0",
  contract_version: Alchemy.Plugin.contract_version(),
  registrations: [
    %Alchemy.Plugin.Registration{
      type: :protocol_handlers,
      key: :mccp,
      owner: :mccp,
      module: AlchemyMccp.Handler,
      contract_version: Alchemy.Plugin.contract_version(),
      metadata: []
    }
  ]
}
```

`metadata: []` is the `init/1` argument when the listener resolves `:mccp`.

**Handler state.** `%{q: q, notify: pid | nil, z: nil | reference}`. `:offer` defaults to `true`. `:notify` defaults to `nil`.

`negotiate/2` for option 86:

| Event | Call | What the handler returns |
|---|---|---|
| `{:do, 86}` | `QMethod.inbound(q, event, true)` | When `:us` becomes `{:yes, _}`, open `z` if it was `nil` and append `{:subnegotiation, 86, <<>>}`. A confirming `DO` adds no `WILL`. A `DO` from `:no` includes the `WILL` `QMethod` returned. |
| `{:dont, 86}` | `QMethod.inbound(q, event, true)` | Set `z` to `nil` without closing it. `QMethod` may return `{:wont, 86}`; `emit_one/2` drops it when core has already moved the side to `:no`. |
| `{:will, 86}` or `{:wont, 86}` | `QMethod.inbound(q, event, false)` | `WILL` from `:no` yields `{:dont, 86}`. `WONT` from `:no` yields `[]`. |
| `{:timeout, 86}` | `QMethod.timeout/3` for `:us`, then `:him` | `[]`. No marker and no zlib open. |
| any other event | none | `[]`, and `q` and `z` are unchanged. |

After each owned negotiation event, when `notify` is set, send `{:alchemy_mccp, :negotiated, event, AlchemyTelnet.QMethod.state(q, side, 86)}`. `side` is `:us` for `DO`, `DONT`, and timeout, and `:him` for `WILL` and `WONT`.

`decode/2` returns `{:pass, state}` for every event. `encode/2` returns `:pass` for every message. Compression is the queue transform, not `encode/2`.

`output_transform/1` returns `{AlchemyMccp.Deflate, %{z: z}}` when `z` is a reference, and `nil` otherwise.

**Bytes the tests build with a twin stream.** In the test process, open a zlib stream with `:zlib.deflateInit/1`, `:zlib.deflate(z, nvt, :sync)` for each outbound chunk that should be compressed, and `:zlib.deflate(z, [], :finish)` for the trailer. Compare those binaries to the recvs. Both sides use the same VM, so the bytes match one default stream and diverge if the server opens a second stream, skips `:sync`, or uses a raw-deflate window. Inflate with a separate `:zlib.inflateInit/1` when the assertion is plaintext. Call `inflateEnd` only after the trailer is included.

| Name | Bytes |
|---|---|
| IAC WILL 86 | `<<255, 251, 86>>` |
| IAC WONT 86 | `<<255, 252, 86>>` |
| IAC DO 86 | `<<255, 253, 86>>` |
| IAC DONT 86 | `<<255, 254, 86>>` |
| IAC SB 86 IAC SE | `<<255, 250, 86, 255, 240>>` |
| NVT of `{:text, "a\nb"}` | `"a\r\nb"` before deflate |

**Live peer.** `AlchemyMccp.TestPeer.with_live_peer/2` copies `test_peer.ex` from telnet and sets `:alchemy_runtime, :plugins` to `[:alchemy_mccp]` after the overrides. It does not modify `AlchemyCore.TestPluginStartup`. The S8 override is `port: mud_port` and `connection: [protocol_handlers: [:mccp], session: AlchemyMccp.TestTextSession]`. `mud_port` is `Application.fetch_env!(:alchemy_core, :mud_port)`, and the test asserts it equals `String.to_integer(System.fetch_env!("MUD_PORT"))`.

`AlchemyMccp.TestTextSession` implements `Alchemy.Session`. `handle_frame({:line, "go"}, state)` returns `{:ok, state, [{:text, "ok"}]}`. `handle_frame({:line, "bye"}, state)` returns `{:stop, :normal, state, [{:text, "bye"}]}`. Any other frame returns no messages. `"ok"` and `"bye"` have no `CR`, `LF`, or `0xFF`, so the NVT plaintext is those same bytes.

**Sibling fixture.** `apps/alchemy_mccp/test/support/fixtures.ex` defines one handler, modelled on `AlchemyEor.TestSibling201`, owning option `201`. It accepts `DO` with `WILL` and turns `{:subnegotiation, 201, bin}` into a frame. It notifies `{:mccp_sibling, 201, :negotiated | :decoded, event}`. It does not use `0`, `1`, `3`, `6`, `24`, `25`, `31`, `85`, `86`, or `87`. `AlchemyTelnet.Handler` is the baseline sibling and is loaded through the mix dependency. Do not reference `AlchemyTelnet.TestSibling`.

**Core-finish fixture.** `apps/alchemy_mccp/test/support/finish_gate.ex` is compiled in Task 1. `AlchemyMccp.TestFinishGate` owns option `210`. `negotiate({:do, 210}, _)` returns `{:ok, true, [{:will, 210}]}`. Any other event returns the state unchanged and `[]`. `output_transform(true)` returns `{AlchemyMccp.TestFinish, %{calls: 0}}`. `output_transform(false)` returns `nil`. `TestFinish.transform/2` returns `{["[", bytes, "]"], state}`. `TestFinish.finish/1` returns `{<<1, 2, 3>>, %{state | calls: state.calls + 1}}` the first time and `{[], state}` after `calls` is at least 1. The state has no zlib resource. This fixture is how S5's ordering is red before Task 2 and green after it, without `AlchemyMccp.Deflate`.

### Invariants

- `alchemy/protocol/handler.ex`, `telnet/encoder.ex`, `telnet/parser.ex`, and `apps/alchemy_telnet/**` are not in the diff. `config/**` is unchanged. `mix.lock` changes only if Mix writes it while adding the app. No new hex dependencies.
- The accepting `IAC SB 86 IAC SE` is raw and is the recv immediately before the first zlib header of that activation. `{:text, _}` pushed before that `DO` is `Encoder.escape/1` and is not compressed.
- One activation uses one `:zlib` stream opened with `deflateInit/1`. Each non-empty push is `:zlib.deflate(z, iodata, :sync)`. `finish/1` is the only `:finish`, and the only `:zlib.close/1`, for that reference.
- After `DONT 86` on an active stream, the next recv is the finish trailer and the recv after that is raw `IAC WONT 86`. Later pushes are raw. No `WILL 86` appears between that `DONT` and a later client `DO 86`.
- A fresh `DO 86` from `:no` starts a new stream and a new raw marker. It does not append to the finished stream.
- `decode/2` and `encode/2` do not call `:zlib`. Inbound bytes are not inflated.
- Options 85 and 87 never appear in `options/0` or in `Connection.info/1`'s option map.
- `alchemy_core`'s compiled `.app` graph never reaches `:alchemy_mccp`.
- With no `{:transform, nil}` in the op list, `DONT`/`WONT` reply order is unchanged. S15 still receives raw `IAC WILL 231` and then bracketed later text.
- Every existing T29, T2, T3, T32, T6, and T16 test stays green.
- No hard-coded port. S8 reads `MUD_PORT`. Every other test uses `AlchemyCore.TestPipeline` `:test_transport` or does not bind a port.
- The README diff is the new `### Mud Client Compression Protocol (MCCP)` subsection only.
- `.maestro/config.yml` lists the plan roles `dev` and `qa`. The README task is `dev` so `maestro feature check` accepts it.

### Commands and setup

From the umbrella root:

1. `bin/setup`.
2. `set -a; . ./.env.worktree; set +a; mix test`.
3. `MIX_ENV=test mix compile --warnings-as-errors`.
4. `mix format --check-formatted`.

`mix test` is the full suite. Postgres on `DB_PORT` is required because booting `:alchemy_core` starts `Alchemy.Repo`. No seed data is loaded. After Task 1, every new scenario test is red. Later tasks run the focused tests they turn green. Task 3 runs the full suite. Do not weaken Task 1 tests to make a later task pass.

## Waves

Four waves. Task 1 is alone in wave 1. Wave 2 is only the core finish hook, so the plugin implementation does not share those files. The plugin depends on that hook. The README task is last and is the only task that touches `README.md`.

### Task 1. Scaffold `apps/alchemy_mccp` and write failing tests for S1–S9
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_mccp/mix.exs, apps/alchemy_mccp/.formatter.exs, apps/alchemy_mccp/test/test_helper.exs, apps/alchemy_mccp/test/support/fixtures.ex, apps/alchemy_mccp/test/support/test_peer.ex, apps/alchemy_mccp/test/support/text_session.ex, apps/alchemy_mccp/test/support/finish_gate.ex, apps/alchemy_mccp/test/mccp_registration_test.exs, apps/alchemy_mccp/test/mccp_negotiation_test.exs, apps/alchemy_mccp/test/mccp_transform_test.exs, apps/alchemy_mccp/test/mccp_lifecycle_test.exs, apps/alchemy_mccp/test/mccp_inbound_test.exs, apps/alchemy_mccp/test/mccp_sibling_coexistence_test.exs, apps/alchemy_mccp/test/mccp_live_boot_test.exs, apps/alchemy_mccp/test/mccp_core_regression_test.exs, mix.lock
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9

Create the app skeleton under "Package and interfaces". Add no `lib/` modules. Tests reach `AlchemyMccp.Manifest`, `AlchemyMccp.Handler`, and `AlchemyMccp.Deflate` through `Module.concat/1` and `apply/3`, so `MIX_ENV=test mix compile --warnings-as-errors` passes while those tests fail at runtime. This is the T6 Task 1 pattern. Commit `mix.lock` only if Mix changed it. The finish-gate fixture is real test-support code and compiles in this task.

Use `AlchemyCore.TestPipeline` `:test_transport` unless the row says otherwise. Default session is `{AlchemyCore.TestSession, notify: self()}`. A handler started with the default `:offer` emits `IAC WILL 86` during `init/1`. Drain that chunk with `TestPipeline.recv/1` before sending client bytes. One flush is one recv. Build compressed expectations with the twin stream in "Package and interfaces". `assert_no_output/1` sleeps 200 ms and checks the test-transport output queue is empty, as `AlchemyEor.TestSilence` does.

| Id | Assertions |
|---|---|
| S1 | `manifest/0` has `id: :mccp`, `version: "0.1.0"`, and `contract_version == Alchemy.Plugin.contract_version()`. `AlchemyCore.PluginLoader.load([:alchemy_mccp])` returns `{:ok, snap}` with one `:protocol_handlers` registration: `key: :mccp`, `owner: :mccp`, `module` the handler, and `options/0 == [86]`. Walk `Application.app_dir(:alchemy_core, "ebin/alchemy_core.app")` and its transitive `:applications` closure, as `dependency_graph_test.exs` does. Assert `:alchemy_mccp` is absent. Also call `AlchemyTelnet.QMethod.new/0` so A1 fails at compile or load time if the telnet beam is missing. |
| S2 | Keep a shadow `AlchemyTelnet.QMethod` and apply the same `request/4` and `inbound/3` calls the handler table specifies. After each step, `Connection.info(conn).options[86]` matches core, and the notify tuple's state equals `QMethod.state/3` on the shadow. Case A, default offer: recv exactly `IAC WILL 86`. Send `IAC DO 86`. Recv exactly `IAC SB 86 IAC SE` and no `WILL`. Shadow `:us` is `{:yes, :empty}`. Send `IAC DO 86` twice more and assert silence for 200 ms, no second marker, and no notify. Send `IAC DONT 86`. Recv the twin finish trailer of a stream that had no `:sync` writes, then exactly one raw `IAC WONT 86`. Assert local `:no`, notify `{:no, :empty}` on `:us`, and silence on a further `IAC DONT 86`. No `WILL 86` after the first offer. Case B, `offer: false`: send `IAC DO 86` and recv exactly `IAC WILL 86` then exactly the marker. A duplicate `DO` is silence. Case C, unsolicited remote: send `IAC WILL 86` three times and recv exactly `IAC DONT 86` each time. Send `IAC WONT 86` and assert silence. `:him` stays `:no`. |
| S3 | Default offer, drain `IAC WILL 86`. Push `{:text, "before\n"}` and recv exactly `"before\r\n"`. Send `IAC DO 86` and recv exactly `<<255, 250, 86, 255, 240>>`. Push `{:text, "after\n"}`. The recv equals the twin `:sync` chunk of `"after\r\n"`, which begins with `<<120, 156>>`, and inflate of that chunk is `"after\r\n"`. The marker recv is not a prefix of the compressed recv. |
| S4 | Default offer, drain `IAC WILL 86`, send `IAC DO 86`, drain the marker. On one inflater, after each push inflate only that recv: `{:text, "one"}`, `{:text, "two\n"}`, and `{:text, <<255>>}`. Plaintext is `"one"`, then `"two\r\n"`, then `<<255, 255>>`. Each recv equals the next `:sync` chunk of one twin stream. The second recv does not start a new zlib member that the same inflater rejects. Do not call `inflateEnd` in this test. Then send `IAC DO 3` with `AlchemyTelnet.Handler` also registered, ahead of MCCP, and assert the next recv is the twin `:sync` chunk of `<<255, 251, 3>>`. Inflate of the concatenation, still without `inflateEnd`, is `"one" <> "two\r\n" <> <<255, 255>> <> <<255, 251, 3>>`. |
| S5 | Tag the ordering test `@tag :core_finish`. Handlers are `[AlchemyMccp.TestFinishGate]` only. Push `{:text, "a"}` and recv `"a"`. Send `IAC DO 210` and recv exactly `<<255, 251, 210>>`. Push `{:text, "b"}` and recv `"[b]"`. Send `IAC DONT 210`. Recv exactly `<<1, 2, 3>>`, then exactly `<<255, 252, 210>>` with no brackets. Push `{:text, "c"}` and recv `"c"`. The fixture's `calls` value, read back by pushing nothing further and by a second `finish/1` in the test process on a state the test builds itself, stays 1 for the connection's single clear. This test fails today because the `WONT` is bracketed and `<<1, 2, 3>>` never appears. The other S5 tests use the real handler. (a) Activate, push `{:text, "ok"}`, send `IAC DONT 86`, recv the twin trailer, then raw `IAC WONT 86`. Inflate of the sync chunk is `"ok"`. Inflate of the trailer is `<<>>`. `inflateEnd` returns `:ok`. A following push `{:text, "raw"}` is exactly `"raw"`. (b) Activate with no body push, `DONT`, trailer inflates to `<<>>`, `inflateEnd` returns `:ok`, then raw `WONT`. (c) After (a), on a fresh connection, activate, push `{:text, "ok"}`, then drive `AlchemyMccp.TestTextSession` with `"bye\r\n"`. Recv the twin `:sync` chunk of `"ok"`, the twin `:sync` chunk of `"bye"`, then the twin trailer. `inflateEnd` returns `:ok`. `TestPipeline.await_closed/1` is `:ok`. `CaptureLog` during this stop does not contain `not_initialized`. (d) Activate, push `{:text, "ok"}`, then `TestTransport.close/1` (peer `:closed`). Await the connection down. Inflate of the bytes already recvd is `"ok"`. `inflateEnd` raises `:data_error`. `CaptureLog` does not contain `not_initialized`. (e) After a finished `DONT`, send `IAC DO 86`. Recv raw `IAC WILL 86`, then the raw marker, then a new stream: push `{:text, "Z"}` and inflate that recv to `"Z"` on a new inflater. The previous trailer is not a prefix of this recv. |
| S6 | Activate MCCP. `:erlang.trace` the connection on `{:zlib, :inflate, :_}` and `{:zlib, :inflate, 3}` with `[:local]`. Send `"hi\r\n"`. Assert `{:session_frame, _, {:line, "hi"}}`. Send `IAC DO 201` split one byte at a time with the sibling fixture registered, and assert one `IAC WILL 201` after inflate (the reply is compressed) and `options[201].local == :yes`. Send `IAC SB 201`, `"a"`, `IAC IAC`, `"b"`, `IAC SE` split across two writes and assert the sibling frame payload is `<<"a", 255, "b">>`. Assert no trace message for `:zlib.inflate`. The session line binary is the parser's line, not an inflated client payload. |
| S7 | Handlers, in order: `AlchemyTelnet.Handler`, the MCCP handler with `notify: self()`, and the option-201 fixture with `notify: self()`. Drain `IAC WILL 86`. Send `IAC DO 86` and drain the raw marker. Send `IAC DO 0` and assert the recv inflates to `<<255, 251, 0>>`. Send `IAC DO 3` and assert inflate `<<255, 251, 3>>`. Send `IAC DO 201` and assert inflate `<<255, 251, 201>>` plus the fixture negotiated notify. Send the sibling SB with an embedded `IAC IAC` and assert the frame payload. Push `{:text, "a\nb"}` and assert inflate `"a\r\nb"`. Assert `options[86].local == :yes`, `options[0].local == :yes`, `options[3].local == :yes`, and `options[201].local == :yes`. Assert no `{:alchemy_mccp, _, _, _}` for options `0`, `3`, or `201`. |
| S8 | `async: false`. Read `mud_port`, assert it equals `System.fetch_env!("MUD_PORT")` parsed as an integer, then listen and close to precheck that it is free. `with_live_peer` as specified above. Assert `ensure_all_started` returned `{:ok, _}` and the listener pid is alive. From the parent, `:gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)`. Read the offer with `recv` of the remaining byte count until 3 bytes: `<<255, 251, 86>>`. Send `<<255, 253, 86>>`. Read exactly 5 bytes: `<<255, 250, 86, 255, 240>>`. Send `"go\r\n"`. Accumulate `:gen_tcp.recv(socket, 0, 2_000)` until one inflater returns `"ok"`. Do not hard-code a compressed length and do not hard-code the port. Close the socket. The `after` in the helper stops the peer. |
| S9 | Handlers: MCCP with notify, the option-201 fixture with notify, and `AlchemyCore.TestSession`. Drain `IAC WILL 86`, send `IAC DO 86`, drain the marker, so the transform is active. (a) Split `IAC DO 201` and `IAC SB 201 "a" IAC IAC "b" IAC SE` one byte per write, and assert the same inflated `WILL 201` and the same sibling frame as an unsplit control. (b) Write `"x" <> <<255, 255>> <> "y\r\n"` and assert `{:session_frame, _, {:line, <<"x", 255, "y">>}}`. (c) `max_frame_bytes: 1_024`, `oversize_policy: :truncate`, and a 4 KiB SB body for option `201`. Assert one frame whose payload is 1 024 bytes, then `"still here\r\n"` becomes `{:line, "still here"}`. Alongside that, `oversize_policy: :disconnect` with the same cap and an SB body for option `201` that passes the cap without a terminator. Assert `TestPipeline.await_closed/1` and that no sibling frame is delivered. (d) For each of `85`, `87`, and `99`, send `IAC DO` three times and assert each inflated reply is `IAC WONT` for that option; send `IAC WILL` three times and assert each inflated reply is `IAC DONT`; send `IAC DONT` and `IAC WONT` and assert silence for 200 ms. `Map.has_key?(Connection.info(conn).options, 85)` is false, and the same for `87`. Assert no `{:alchemy_mccp, _, _, _}` for `85`, `87`, `99`, or the sibling SB. (e) `max_output_queue_bytes: 32_768`, stall the test transport, push `{:text, :binary.copy("A", 16_384)}` until `Connection.push/2` returns `{:error, :slow_client}`, and assert `await_closed`. The limit still applies while the transform is active. |

Finish with `MIX_ENV=test mix compile --warnings-as-errors` passing (this proves A1). Every new test fails. The `:core_finish` test fails inside `mccp_lifecycle_test.exs`; the rest fail because the handler and deflate modules are missing. Commit the red tests with the scaffold.

### Task 2. Finish an outgoing transform before the bytes that follow it
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy/protocol/transform.ex, apps/alchemy_core/lib/alchemy_core/connection/output_queue.ex, apps/alchemy_core/lib/alchemy_core/connection/negotiation.ex, apps/alchemy_core/lib/alchemy_core/connection.ex
**Covers:** S5

Implement the core finish hook under "Core changes and merge risk" and "Decision: the zlib stream lives in the queue's transform state". Do not edit `handler.ex`, `encoder.ex`, `parser.ex`, `gate/4`, or any Task 1 test.

`set_transform/2` order when a transform is already installed: call `finish/1` only if `Code.ensure_loaded?(module)` and `function_exported?(module, :finish, 1)`; store `transform: nil`; `push/2` the trailer so it is not passed through a transform; then store the caller's new transform. An empty trailer uses the existing size-0 push and writes nothing. On overflow, leave the transform cleared and return `{:overflow, queue}`. `apply_ops/2` treats that like `enqueue/2`: `close_transport`, then stop `{:shutdown, :slow_client}`.

`owned/6`'s negative `:yes` arm calls `call/5` with an empty initial op list and runs the reply through `place_negative_reply/2`. No other clause in `owned/6` changes.

`close_transport/1` calls `set_transform(queue, nil)` before `adapter.close/1` and returns the state whose queue holds that result. The four callers listed in the merge table pass that state to `{:stop, _, state}`. `terminate/2` still invokes the session `terminate/2` when the session has started, and it calls `release_transform/1` on the queue. `release_transform/1` is a no-op when `transform` is `nil`, which is the state a local close now stores.

Do not edit Task 1 tests. From the umbrella root, with `.env.worktree` sourced, run `mix test apps/alchemy_mccp/test/mccp_lifecycle_test.exs --only core_finish`. That test must pass. The other tests in that file stay red until Task 3. Also run `apps/alchemy_core/test/connection_negotiation_test.exs`, `apps/alchemy_core/test/protocol_pipeline_test.exs`, and `apps/alchemy_core/test/backpressure_test.exs`. S15 stays green: raw `IAC WILL 231`, then bracketed `"b"`. Run `MIX_ENV=test mix compile --warnings-as-errors`.

### Task 3. Implement the MCCP handler, deflate transform, and manifest
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2
**Files:** apps/alchemy_mccp/lib/alchemy_mccp/handler.ex, apps/alchemy_mccp/lib/alchemy_mccp/deflate.ex, apps/alchemy_mccp/lib/alchemy_mccp/manifest.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9

Implement `AlchemyMccp.Manifest`, `AlchemyMccp.Handler`, and `AlchemyMccp.Deflate` per "Package and interfaces" and the negotiation table. Open zlib only on the connection process, only when a `DO 86` has just made `:us` `{:yes, _}`, and only with `:zlib.deflateInit/1`. `transform/2` uses `:sync`. `finish/1` uses `:finish`, then `deflateEnd`, then `close`, and the `%{z: nil}` clause does not call `:zlib` again.

The marker is only the `{:subnegotiation, 86, <<>>}` out. `encode/2` stays `:pass`. `decode/2` stays `:pass`. `output_transform/1` returns `nil` when `z` is `nil`, which is what makes `gate/4` emit `{:transform, nil}` on `DONT`.

Do not edit `apps/alchemy_core`, `apps/alchemy_telnet`, `config`, or Task 1 tests. A failing S2, S3, S4, or S5 is a handler or deflate bug, or a Task 2 ordering bug if `--only core_finish` has regressed. It is not a reason to loosen the test.

Run `bin/setup` if the database is not already up, then `set -a; . ./.env.worktree; set +a; mix test`, `MIX_ENV=test mix compile --warnings-as-errors`, and `mix format --check-formatted`. All of S1–S9 and the existing suite must pass.

### Task 4. Document the MCCP subsection
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 3
**Files:** README.md
**Covers:** S1, S3, S5, S8

Add `### Mud Client Compression Protocol (MCCP)` at the end of `## Telnet socket server`, after `### End of Record (EOR)` and before `## Plugins`. Insert only that subsection. Do not edit the EOR subsection, the baseline subsection, the NVT paragraph, the transform example, or any other heading. Sibling tasks own their own subsections.

The subsection should cover:

- the `apps/alchemy_mccp` app, plugin id `:mccp`, registration key `:mccp`, and option 86 only;
- how to enable it: add `:alchemy_mccp` to `config :alchemy_runtime, :plugins` and `:mccp` to `connection: [protocol_handlers: [...]]`. It is off by default. `:alchemy_telnet` must be on the code path because the handler calls `AlchemyTelnet.QMethod`. Core does not depend on `:alchemy_mccp`;
- the default `WILL 86`, acceptance by `DO 86`, the raw `IAC SB 86 IAC SE` before any compressed byte, silence on a duplicate `DO`, and `DONT 86` for an unsolicited `WILL 86`;
- `DONT 86` while compression is on: the zlib stream is finished, then one raw `WONT 86`, then raw output. A `DONT` that refuses the pending offer sends nothing. The server does not send another `WILL 86` until the client sends `DO 86` again, which starts a new stream and a new marker;
- outbound only. Inbound bytes are not decompressed. Options 85 and 87 are not implemented; the core refuses `DO`/`WILL` for them on every request;
- the listener port comes from `MUD_PORT`. Do not publish a hard-coded port.

Do not touch code or tests. The role is `dev` because `.maestro/config.yml` does not register `tech-writer`, and the plan checker rejects an unknown role.

## Risks

- **`WONT` ahead of the clear compresses the reply and drops the stream.** That is the current `owned/6` order plus `set_transform/2` discarding the old state. Task 2's `place_negative_reply/2` is what puts `{:transform, nil}` first, and only when this call actually clears. S5's `:core_finish` test locks the trailer-then-raw-`WONT` order with a fixture that has no zlib.
- **A later `output_transform/1` does not update the queue.** `gate/4` ignores the return while `transform_owner` is this handler. A second `:zlib.open/0` in that callback would leak. The handler opens `z` once per activation and returns that same reference.
- **`finish/1` on the wrong process, or twice.** The stream's controlling process is the connection. `deflate` from the test process raises `:not_on_controlling_process`. A second `:zlib.close/1` raises `:not_initialized`. Task 3's `finish/1` closes once; Task 2 threads the cleared queue into `terminate/2` so a local close and the following terminate do not both close. S5's `CaptureLog` assertion is the double-close guard.
- **`inflateEnd` without the trailer.** Sync-flushed chunks inflate, and `inflateEnd` raises `:data_error` until the trailer arrives. S4 must not call `inflateEnd`. S5 calls it only after the trailer. Peer `:closed` is the case where the trailer is absent on purpose.
- **Trailer dropped when a write is in flight.** `close_transport/1` does not force a second socket write. The S5 session-stop case waits until the queue is idle, then the trailer is flushed. A stall plus an immediate close can release zlib and still omit the trailer. Do not change the one-in-flight rule to paper over that.
- **Other handlers' `DONT` replies stay compressed while MCCP is on.** `place_negative_reply/2` moves a reply only when that same call clears the transform. An EOR or baseline `DONT` does not clear MCCP's transform, so that `WONT` stays inside the stream. S7 covers baseline replies while MCCP is active.
- **First encoder wins, and MCCP must not win.** `encode/2` returns `:pass`, so core NVT-encodes `{:text, _}` and `{:prompt, _}` and the transform then deflates those bytes. An `encode/2` that returned `{:ok, _, _}` would skip NVT and still be deflated, and a `0xFF` in the text would not be doubled.
- **Sibling option numbers.** The fixture uses `201` because T9, T10, and T12 are not in this worktree. Replacing it with a real plugin must keep "MCCP answers only 86".
- **Release contents.** Whether the `alchemy` release includes `:alchemy_mccp` and `:alchemy_telnet`, and whether either is enabled by default, is the same product decision T6 and T16 left open. This plan does not change the release.
- **README and core merge.** The new subsection is the only README edit. The core diff is the function list in "Core changes and merge risk". `handler.ex` is untouched so it does not collide with T9/T12's behaviour edits. `negotiation.ex` still can: the conflict is the `:yes` arm of the negative `owned/6` and the new helper under it.
- **Assumption A1 fails.** If `AlchemyCore.TestPipeline` is not on the plugin test path, copy the driver into `apps/alchemy_mccp/test/support` instead of changing core's test support.
- **Port contention (A2).** S8 binds `MUD_PORT`. The precheck makes a busy port fail immediately. Do not point S8 at port `0`, and do not write a literal port into the test.

## Unresolved

- Whether the `alchemy` release should include `:alchemy_mccp` (and the `:alchemy_telnet` beams it calls) and whether either plugin should be enabled by default. Both stay out of this task.
