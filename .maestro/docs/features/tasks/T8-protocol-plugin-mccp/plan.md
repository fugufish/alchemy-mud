# Plan: Protocol plugin: MCCP
**Status:** Approved
**Task:** T8 Protocol plugin: MCCP (#8)
**PRD:** GitHub issue #8@4fadaf8

## Global constraints

Source of truth: approved `qa-plan.md` @ `2fafc4e` (AC1–AC9, S1–S9). There is no architecture doc or UX doc. Every scenario is automated, and none is user-facing. No UX document, seed data, sign-off accounts, flags, or `.maestro/signoff/*.local.json` are needed. The repository's idempotent `bin/setup` is the only setup step. It provisions local Postgres from `.env.worktree`. MCCP has no migrations and no accounts.

**Main before Task 2.** The controller merges `main` into this branch before dispatching Task 2. Task 2 builds on the core T9 and T12 have left on `main`. T9 is PR #65 (integrating). T12 is PR #69 (queued). Both are expected to merge before this task's build. If T9 #65 or T12 #69 is not on `main` when Task 2 is due, the dev stops and asks the controller before starting Task 2. The compatibility rules are in "Core changes and merge risk".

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
- `README.md` ends `## Telnet socket server` with `### End of Record (EOR)`, then `## Plugins`. Sessions T9 (MTTS, PR #65) and T12 (ECHO, PR #69) edit `connection.ex`, `connection/negotiation.ex`, and `alchemy/protocol/handler.ex`, and each appends its own README subsection. Those edits are not in this worktree. They are expected on `main` before Task 2 is dispatched. What each one changes, and what Task 2 must leave alone, is in "Core changes and merge risk".
- `AlchemyCore.Transport.ThousandIsland.send/2` posts `{:alchemy_write, ref, bytes}` to the handler pid and returns `:ok`. `close/1` then shuts the socket down with `ThousandIsland.Socket.shutdown(socket, :read_write)`. A trailer enqueued in the same turn as `close/1` is a message sitting behind a socket that is already shut. That is why a graceful finish cannot run inside `close_transport/1`.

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

T9 (PR #65, integrating) and T12 (PR #69, queued) will likely merge to `main` before this task's build. The controller merges that `main` into this branch before dispatching Task 2, so Task 2 edits the post-merge functions below. This task does not edit `handler.ex`. It edits `connection.ex` and `connection/negotiation.ex`, plus `transform.ex` and `output_queue.ex`, which those sessions are not described as editing.

T9 adds a `{:frames, _}` op to `apply_ops/2` and to `call/5`. It does not touch `close_transport/1`, `terminate/2`, or `owned/6`. Task 2 passes `{:frames, _}` through `apply_ops/2` untouched: the only edit in that function is the `{:transform, _}` clause. `call/5` is not edited. `place_negative_reply/2` keeps every op that is not `{:transform, nil}`, so a frames op stays after the refusal it moved:

```elixir
defp place_negative_reply(ops, reply) do
  case Enum.split_with(ops, &match?({:transform, nil}, &1)) do
    {[], _} -> [reply | ops]
    {clears, rest} -> clears ++ [reply | rest]
  end
end
```

`rest` keeps its order. A `{:frames, _}` in `rest` is after `reply`.

T12 adds a `:wantno` arm to the positive `owned/6` and a `:wantno` arm to the negative `owned/6`, and it changes emit/apply so a handler disable from `:yes` enters `:wantno`. `place_negative_reply/2` is applied only to the negative `:yes` arm. Both `:wantno` arms stay as T12 left them. If that negative `:yes` arm still passes the refusal as `call/5`'s initial ops, replace those initial ops with `[]` and run `place_negative_reply/2` on the returned list. Do not add the helper to either `:wantno` arm.

| File | Functions | Why |
|---|---|---|
| `alchemy/protocol/transform.ex` | behaviour callback `finish/1` | Optional. `@optional_callbacks finish: 1`. Existing `Bracket` stays valid. |
| `connection/output_queue.ex` | `set_transform/2`; new `release_transform/1` | `set_transform/2` finishes the outgoing module when it exports `finish/1`, pushes that trailer with the transform cleared, then stores the new transform. Return becomes `{:ok, t()} \| {:overflow, t()}`. `release_transform/1` calls `finish/1` and drops the trailer. It does not push and does not send. |
| `connection/negotiation.ex` | `owned/6` negative `:yes` arm only; new `place_negative_reply/2` | The negative reply stays first unless this same call produced `{:transform, nil}`. Then the clear is first and the reply follows it, and any `{:frames, _}` follows the reply. Positive verbs, `:wantno` arms, timeouts, unowned refusals, and `gate/4` stay as they are. |
| `connection.ex` | `apply_ops/2` `{:transform, _}` clause; `maybe_finish_close/1`; both `terminate/2` clauses | `close_transport/1` stays `adapter.close(handle)` and returns nothing. Its four stop-tuple callers stay as they are: the idle-timeout `handle_info/2`, the oversize `:disconnect` arm of `transport_event/2`, the overflow arm of `enqueue/2`, and the idle close inside `maybe_finish_close/1` (`close_transport(state)` then `{:stop, _, state}` with that same `state`). `maybe_finish_close/1` gains a finish step before that idle close. Both `terminate/2` clauses call `release_transform/1`. |

With no `{:transform, nil}` in `ops`, `place_negative_reply/2` returns `[reply | ops]`, which is the list `owned/6` builds today. `AlchemyCore.TestProtocol.Gated` keeps `output_transform/1` returning the bracket transform after any non-`DO` event, so a `DONT` on option 231 does not clear the transform and S15 does not move. MCCP's `DONT` returns `nil` from `output_transform/1`, so the clear is present and the `WONT` follows it.

`set_transform/2` returns `{:ok, queue}` or `{:overflow, queue}`. Every caller unwraps both. The callers after this change are `apply_ops/2`'s `{:transform, _}` clause and `maybe_finish_close/1`.

`apply_ops/2` stores `{:ok, queue}` and continues. On `{:overflow, queue}` it stores the queue, calls the unchanged `close_transport/1`, and stops `{:shutdown, :slow_client}`, the same stop `enqueue/2` already uses. The `{:frames, _}` clause T9 adds is left as it is.

`maybe_finish_close/1` is the only close-path caller of `set_transform/2`. When `closing` is `{:stop, reason}` and the queue is idle and `queue.transform` is set, it calls `set_transform(queue, nil)` and unwraps:

- `{:ok, queue}` stores the queue and does not close in that arm. `set_transform/2` has already called `finish/1` and pushed the trailer with the transform cleared. A non-empty trailer is in flight (`idle?/1` is false), so `maybe_finish_close/1` returns `{:ok, state}`. The connection stays up. `transport_event(:sent, _)` runs `OutputQueue.sent/1` and calls `maybe_finish_close/1` again. That call sees an idle queue and `transform == nil`, and only then runs the existing lines `close_transport(state)` and `{:stop, stop_reason(reason), state}`.
- A size-0 trailer does not call `send/2`, so the queue is still idle after `{:ok, queue}`. The same call then takes that idle close. Nothing was posted to the socket, so the shutdown does not race a write.
- `{:overflow, queue}` stores the queue. `finish/1` has run and the trailer was not appended. This arm calls `close_transport(state)` and returns `{:stop, {:shutdown, :slow_client}, state}`. There is no `:sent` coming: `push/2` does not start a write when it overflows, and `in_flight` is still 0.

`close_transport/1` is not given a queue and does not return state. The four existing call sites keep the `state` they already pass to `{:stop, _, state}`.

```elixir
defp maybe_finish_close(%{closing: {:stop, reason}} = state) do
  case finish_if_idle(state) do
    {:overflow, state} ->
      close_transport(state)
      {:stop, {:shutdown, :slow_client}, state}

    {:ok, state} ->
      if OutputQueue.idle?(state.queue) do
        close_transport(state)
        {:stop, stop_reason(reason), state}
      else
        {:ok, state}
      end
  end
end

defp maybe_finish_close(state), do: {:ok, state}

defp finish_if_idle(%{queue: %{transform: nil}} = state), do: {:ok, state}

defp finish_if_idle(%{queue: queue} = state) do
  if OutputQueue.idle?(queue) do
    case OutputQueue.set_transform(queue, nil) do
      {:ok, queue} -> {:ok, %{state | queue: queue}}
      {:overflow, queue} -> {:overflow, %{state | queue: queue}}
    end
  else
    {:ok, state}
  end
end
```

Idle timeout, oversize disconnect, enqueue overflow, peer `:closed`, transport `:error`, and transport `:DOWN` do not call `set_transform/2` on the way out. Both `terminate/2` clauses call `release_transform/1`, which finishes and drops the trailer. The `session_started: true` clause calls the session `terminate/2` inside `try`, and `release_transform/1` is in `after`, so a session terminate that raises still releases the stream. The `session_started: false` clause has no session callback; it calls `release_transform/1` and returns `:ok`. A second `release_transform/1` on a queue whose transform is already `nil` is a no-op, which is the state a graceful finish stores before `terminate/2`.

```elixir
def terminate(reason, %{session_started: true, session: {module, session_state}} = state) do
  try do
    if Code.ensure_loaded?(module) and function_exported?(module, :terminate, 2) do
      module.terminate(reason, session_state)
    end
  after
    _ = OutputQueue.release_transform(state.queue)
  end

  :ok
end

def terminate(_reason, state) do
  _ = OutputQueue.release_transform(state.queue)
  :ok
end
```

**Delivery guarantee.** A trailer is delivered on a graceful session stop and on `DONT` (the `DONT` path is `place_negative_reply/2` plus `apply_ops/2`, while the socket stays open). Idle timeout, oversize, overflow, peer close, and transport error release the stream through `release_transform/1` and do not deliver a trailer. Bytes already sync-flushed stay a valid inflate prefix, and `inflateEnd` raises `:data_error` until a trailer is present. That is the peer-close assertion. A brutal kill (`Process.exit/2` with `:kill`) does not run `terminate/2`. It delivers no trailer and does not call `finish/1`. The zlib reference is a resource owned by the connection process; reclamation on that kill is the VM's when the process dies. That kill path is the assumption behind "close exactly once" for a process that never gets a callback. `finish/1` itself still closes exactly once on every path that does run.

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

**`init/1`.** `notify` is `Keyword.get(opts, :notify)`. When `:offer` is true, `{q, outs} = QMethod.request(QMethod.new(), :us, 86, :enable)` and `outs` is `[{:will, 86}]`. When `:offer` is false, `q` is `QMethod.new()` and `outs` is `[]`. The callback returns `{:ok, %{q: q, notify: notify, z: nil}, outs}`. It does not call `:zlib`. `init_handlers/1` emits those outs raw and does not consult `output_transform/1`.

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

**Sibling fixture.** `apps/alchemy_mccp/test/support/fixtures.ex` defines one handler, modelled on `AlchemyEor.TestSibling201`, owning option `201`. It accepts `DO` with `WILL` and turns `{:subnegotiation, 201, bin}` into a frame. It notifies `{:mccp_sibling, 201, :negotiated | :decoded, event}`. It does not use `0`, `1`, `3`, `6`, `24`, `25`, `31`, `85`, `86`, or `87`. `AlchemyTelnet.Handler` is the baseline sibling and is loaded through the mix dependency. Do not reference `AlchemyTelnet.TestSibling`. The same file defines the two ad-hoc session modules for S5 finish-count paths (1) and (5). One returns `{:stop, :normal, state, []}` from `handle_frame({:line, "bye"}, _)`. The other raises `RuntimeError` from `terminate/2`.

**Core-finish fixture.** `apps/alchemy_mccp/test/support/finish_gate.ex` is compiled in Task 1. `AlchemyMccp.TestFinishGate` owns option `210`. `init/1` returns `{:ok, %{active: false, notify: Keyword.get(opts, :notify)}, []}`. `negotiate({:do, 210}, state)` returns `{:ok, %{state | active: true}, [{:will, 210}]}`. `negotiate({:dont, 210}, state)` returns `{:ok, %{state | active: false}, []}`. `output_transform(%{active: false})` returns `nil`, so `gate/4` appends `{:transform, nil}`. The handler state keeps `notify` beside `active`, and `finish/1` sends to that pid. Any other event returns the state unchanged and `[]`. `output_transform(%{active: true, notify: notify})` returns `{AlchemyMccp.TestFinish, %{calls: 0, notify: notify}}`.

`AlchemyMccp.TestFinish` has no `@behaviour` and no `@impl` attributes. `transform/2` returns `{["[", bytes, "]"], state}`. `finish/1` sends `{:finished, calls + 1}` to `state.notify` when that pid is set, then returns `{<<1, 2, 3>>, %{state | calls: state.calls + 1}}` the first time and `{[], %{state | calls: state.calls + 1}}` after that. The state has no zlib resource. Leaving the behaviour off is what keeps `MIX_ENV=test mix compile --warnings-as-errors` clean in Task 1, before `finish/1` is a callback, and in Task 2, after it is an optional callback: an `@impl` on `finish/1` would warn before the callback exists, and a `@behaviour` plus an unimplemented `@impl` on `finish/1` would warn once the callback exists. This fixture is how S5's ordering is red before Task 2 and green after it, without `AlchemyMccp.Deflate`.

### Invariants

- `alchemy/protocol/handler.ex`, `telnet/encoder.ex`, `telnet/parser.ex`, and `apps/alchemy_telnet/**` are not in the diff. `config/**` is unchanged. `mix.lock` changes only if Mix writes it while adding the app. No new hex dependencies.
- The accepting `IAC SB 86 IAC SE` is raw and is the recv immediately before the first zlib header of that activation. `{:text, _}` pushed before that `DO` is `Encoder.escape/1` and is not compressed.
- One activation uses one `:zlib` stream opened with `deflateInit/1`. Each non-empty push is `:zlib.deflate(z, iodata, :sync)`. `finish/1` is the only `:finish`, and the only `:zlib.close/1`, for that reference. A graceful session stop and a `DONT` each deliver that trailer once. Idle timeout, oversize, overflow, peer close, and transport error each call `finish/1` once from `release_transform/1` and drop the trailer. A brutal kill does not call `finish/1`.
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
**Files:** apps/alchemy_mccp/mix.exs, apps/alchemy_mccp/.formatter.exs, apps/alchemy_mccp/test/test_helper.exs, apps/alchemy_mccp/test/support/fixtures.ex, apps/alchemy_mccp/test/support/test_silence.ex, apps/alchemy_mccp/test/support/test_peer.ex, apps/alchemy_mccp/test/support/text_session.ex, apps/alchemy_mccp/test/support/finish_gate.ex, apps/alchemy_mccp/test/mccp_registration_test.exs, apps/alchemy_mccp/test/mccp_negotiation_test.exs, apps/alchemy_mccp/test/mccp_transform_test.exs, apps/alchemy_mccp/test/mccp_lifecycle_test.exs, apps/alchemy_mccp/test/mccp_inbound_test.exs, apps/alchemy_mccp/test/mccp_sibling_coexistence_test.exs, apps/alchemy_mccp/test/mccp_live_boot_test.exs, apps/alchemy_mccp/test/mccp_core_regression_test.exs, mix.lock
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9

Create the app skeleton under "Package and interfaces". Add no `lib/` modules. Tests reach `AlchemyMccp.Manifest`, `AlchemyMccp.Handler`, and `AlchemyMccp.Deflate` through `Module.concat/1` and `apply/3`, so `MIX_ENV=test mix compile --warnings-as-errors` passes while those tests fail at runtime. This is the T6 Task 1 pattern. Commit `mix.lock` only if Mix changed it. The finish-gate fixture is real test-support code and compiles in this task.

Use `AlchemyCore.TestPipeline` `:test_transport` unless the row says otherwise. Default session is `{AlchemyCore.TestSession, notify: self()}`. A handler started with the default `:offer` emits `IAC WILL 86` during `init/1`, from `QMethod.request(q, :us, 86, :enable)`. Drain that chunk with `TestPipeline.recv/1` before sending client bytes. One flush is one recv. Build compressed expectations with the twin stream in "Package and interfaces". `AlchemyMccp.TestSilence.assert_no_output/1` lives in `apps/alchemy_mccp/test/support/test_silence.ex`. It sleeps 200 ms and checks the test-transport output queue is empty, as `AlchemyEor.TestSilence` does.

| Id | Assertions |
|---|---|
| S1 | `manifest/0` has `id: :mccp`, `version: "0.1.0"`, and `contract_version == Alchemy.Plugin.contract_version()`. `AlchemyCore.PluginLoader.load([:alchemy_mccp])` returns `{:ok, snap}` with one `:protocol_handlers` registration: `key: :mccp`, `owner: :mccp`, `module` the handler, and `options/0 == [86]`. Walk `Application.app_dir(:alchemy_core, "ebin/alchemy_core.app")` and its transitive `:applications` closure, as `dependency_graph_test.exs` does. Assert `:alchemy_mccp` is absent. Also call `AlchemyTelnet.QMethod.new/0` so A1 fails at compile or load time if the telnet beam is missing. |
| S2 | Keep a shadow `AlchemyTelnet.QMethod` and apply the same `request/4` and `inbound/3` calls the handler table specifies. After each step, `Connection.info(conn).options[86]` matches core, and the notify tuple's state equals `QMethod.state/3` on the shadow. Case A, default offer: recv exactly `IAC WILL 86`. Send `IAC DO 86`. Recv exactly `IAC SB 86 IAC SE` and no `WILL`. Shadow `:us` is `{:yes, :empty}`. Send `IAC DO 86` twice more and assert silence for 200 ms, no second marker, and no notify. Send `IAC DONT 86`. Recv the twin finish trailer of a stream that had no `:sync` writes, then exactly one raw `IAC WONT 86`. Assert local `:no`, notify `{:no, :empty}` on `:us`, and silence on a further `IAC DONT 86`. No `WILL 86` after the first offer. Case B, `offer: false`: send `IAC DO 86` and recv exactly `IAC WILL 86` then exactly the marker. A duplicate `DO` is silence. Case C, unsolicited remote: send `IAC WILL 86` three times and recv exactly `IAC DONT 86` each time. Send `IAC WONT 86` and assert silence. `:him` stays `:no`. |
| S3 | Default offer, drain `IAC WILL 86`. Push `{:text, "before\n"}` and recv exactly `"before\r\n"`. Send `IAC DO 86` and recv exactly `<<255, 250, 86, 255, 240>>`. Push `{:text, "after\n"}`. The recv equals the twin `:sync` chunk of `"after\r\n"`, which begins with `<<120, 156>>`, and inflate of that chunk is `"after\r\n"`. The marker recv is not a prefix of the compressed recv. |
| S4 | Default offer, drain `IAC WILL 86`, send `IAC DO 86`, drain the marker. On one inflater, after each push inflate only that recv: `{:text, "one"}`, `{:text, "two\n"}`, and `{:text, <<255>>}`. Plaintext is `"one"`, then `"two\r\n"`, then `<<255, 255>>`. Each recv equals the next `:sync` chunk of one twin stream. The second recv does not start a new zlib member that the same inflater rejects. Do not call `inflateEnd` in this test. Then send `IAC DO 3` with `AlchemyTelnet.Handler` also registered, ahead of MCCP, and assert the next recv is the twin `:sync` chunk of `<<255, 251, 3>>`. Inflate of the concatenation, still without `inflateEnd`, is `"one" <> "two\r\n" <> <<255, 255>> <> <<255, 251, 3>>`. |
| S5 | Tag the ordering test and the finish-count test `@tag :core_finish`. Handlers are `[{AlchemyMccp.TestFinishGate, notify: self()}]` only, and the session is `AlchemyMccp.TestTextSession`. Push `{:text, "a"}` and recv `"a"`. Send `IAC DO 210` and recv exactly `<<255, 251, 210>>`. Push `{:text, "b"}` and recv `"[b]"`. Send `IAC DONT 210`. Recv exactly `<<1, 2, 3>>`, then exactly `<<255, 252, 210>>` with no brackets. `assert_receive {:finished, 1}`. Push `{:text, "c"}` and recv `"c"`. Then session-stop with `AlchemyMccp.TestTextSession` on `"bye\r\n"` (raw `"bye"`, because the transform is already clear) and `await_closed`, then `TestTransport.close/1` (peer `:closed` against that client). `refute_receive {:finished, _}` after the `DONT` message: teardown does not finish again. This test fails today because the `WONT` is bracketed and `<<1, 2, 3>>` never appears. The same file has a second `@tag :core_finish` test that counts `{:finished, n}` once per path, each on its own connection with the gate's `notify: self()` and the transform activated by `IAC DO 210`, and `refute_receive`s a second message after the connection is down. The two ad-hoc session modules live in `apps/alchemy_mccp/test/support/fixtures.ex`. Paths: (1) normal stop, the module whose `handle_frame({:line, "bye"}, _)` returns `{:stop, :normal, state, []}`, and the recv includes `<<1, 2, 3>>`; (2) peer close via `TestTransport.close/1`, no `<<1, 2, 3>>` on the wire; (3) transport error, `send(conn, {:alchemy_transport, :sys.get_state(conn).handle.ref, {:error, :econnreset}})`, no trailer byte; (4) overflow, `TestTransport.stall/1`, `max_output_queue_bytes: 32_768`, push `{:text, :binary.copy("A", 16_384)}` until `{:error, :slow_client}` (TestFinish wraps bytes, so the queue grows), and the trailer is not required on the wire; (5) callback crash, the module whose `terminate/2` raises `RuntimeError`, stopped by peer close. `ExUnit.CaptureLog.capture_log/1` wraps that peer close, and `{:finished, 1}` still arrives because `release_transform/1` is in `after`. `mccp_transform_test.exs` is `async: false`. It has the direct `AlchemyMccp.Deflate` case, reached through `apply/3`, and that case is not tagged `:core_finish` (the module is absent until Task 3). First `finish/1` on `%{z: z}` after one `:sync` write returns `{trailer, %{z: nil}}` where inflate of the sync chunk plus `trailer` then `inflateEnd` returns `:ok`. Second `finish(%{z: nil})` returns `{[], %{z: nil}}`. Around that second call, `:erlang.trace(self(), true, [:call])` and `:erlang.trace_pattern({:zlib, :_, :_}, true, [:local])` show no `:zlib` call. The module's `on_exit` calls `:erlang.trace_pattern({:zlib, :_, :_}, false, [:local])`. The other S5 tests use the real handler. (a) Activate, push `{:text, "ok"}`, send `IAC DONT 86`, recv the twin trailer, then raw `IAC WONT 86`. Inflate of the sync chunk is `"ok"`. Inflate of the trailer is `<<>>`. `inflateEnd` returns `:ok`. A following push `{:text, "raw"}` is exactly `"raw"`. (b) Activate with no body push, `DONT`, trailer inflates to `<<>>`, `inflateEnd` returns `:ok`, then raw `WONT`. (c) On a fresh connection, activate, push `{:text, "ok"}`, then drive `AlchemyMccp.TestTextSession` with `"bye\r\n"`. Recv the twin `:sync` chunk of `"ok"`, the twin `:sync` chunk of `"bye"`, then the twin trailer. `inflateEnd` returns `:ok`. `TestPipeline.await_closed/1` is `:ok`. `CaptureLog` during this stop does not contain `not_initialized`. (d) Activate, push `{:text, "ok"}`, then `TestTransport.close/1` (peer `:closed`). Await the connection down. Inflate of the bytes already recvd is `"ok"`. `inflateEnd` raises `:data_error`. `CaptureLog` does not contain `not_initialized`. (e) After a finished `DONT`, send `IAC DO 86`. Recv raw `IAC WILL 86`, then the raw marker, then a new stream: push `{:text, "Z"}` and inflate that recv to `"Z"` on a new inflater. The previous trailer is not a prefix of this recv. |
| S6 | The module is `async: false`. Activate MCCP. `:erlang.trace(conn, true, [:call])`, then `:erlang.trace_pattern({:zlib, :inflate, :_}, true, [:local])` and `:erlang.trace_pattern({:zlib, :inflateInit, :_}, true, [:local])`. `on_exit` turns those patterns off with `:erlang.trace_pattern({:zlib, :inflate, :_}, false, [:local])` and `:erlang.trace_pattern({:zlib, :inflateInit, :_}, false, [:local])`. Send `"hi\r\n"`. Assert `{:session_frame, _, {:line, "hi"}}`. Send `IAC DO 201` split one byte at a time with the sibling fixture registered, and assert one `IAC WILL 201` after inflate (the reply is compressed) and `options[201].local == :yes`. Send `IAC SB 201`, `"a"`, `IAC IAC`, `"b"`, `IAC SE` split across two writes and assert the sibling frame payload is `<<"a", 255, "b">>`. Assert no trace message for `:zlib.inflate` or `:zlib.inflateInit`. The session line binary is the parser's line, not an inflated client payload. |
| S7 | Handlers, in order: `AlchemyTelnet.Handler`, the MCCP handler with `notify: self()`, and the option-201 fixture with `notify: self()`. Drain `IAC WILL 86`. Send `IAC DO 86` and drain the raw marker. Send `IAC DO 0` and assert the recv inflates to `<<255, 251, 0>>`. Send `IAC DO 3` and assert inflate `<<255, 251, 3>>`. Send `IAC DO 201` and assert inflate `<<255, 251, 201>>` plus the fixture negotiated notify. Send the sibling SB with an embedded `IAC IAC` and assert the frame payload. Push `{:text, "a\nb"}` and assert inflate `"a\r\nb"`. Assert `options[86].local == :yes`, `options[0].local == :yes`, `options[3].local == :yes`, and `options[201].local == :yes`. Assert no `{:alchemy_mccp, _, _, _}` for options `0`, `3`, or `201`. |
| S8 | `async: false`. Read `mud_port`, assert it equals `System.fetch_env!("MUD_PORT")` parsed as an integer, then listen and close to precheck that it is free. `with_live_peer` as specified above. Assert `ensure_all_started` returned `{:ok, _}` and the listener pid is alive. From the parent, `:gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)`. Read the offer with `recv` of the remaining byte count until 3 bytes: `<<255, 251, 86>>`. Send `<<255, 253, 86>>`. Read exactly 5 bytes: `<<255, 250, 86, 255, 240>>`. Send `"go\r\n"`. Accumulate `:gen_tcp.recv(socket, 0, 2_000)` until one inflater returns `"ok"`. Do not hard-code a compressed length and do not hard-code the port. Close the socket. The `after` in the helper stops the peer. |
| S9 | Handlers: MCCP with notify, the option-201 fixture with notify, and `AlchemyCore.TestSession`. Drain `IAC WILL 86`, send `IAC DO 86`, drain the marker, so the transform is active. (a) Split `IAC DO 201` and `IAC SB 201 "a" IAC IAC "b" IAC SE` one byte per write, and assert the same inflated `WILL 201` and the same sibling frame as an unsplit control. (b) Write `"x" <> <<255, 255>> <> "y\r\n"` and assert `{:session_frame, _, {:line, <<"x", 255, "y">>}}`. (c) `max_frame_bytes: 1_024`, `oversize_policy: :truncate`, and a 4 KiB SB body for option `201`. Assert one frame whose payload is 1 024 bytes, then `"still here\r\n"` becomes `{:line, "still here"}`. Alongside that, `oversize_policy: :disconnect` with the same cap and an SB body for option `201` that passes the cap without a terminator. Assert `TestPipeline.await_closed/1` and that no sibling frame is delivered. (d) For each of `85`, `87`, and `99`, send `IAC DO` three times and assert each inflated reply is `IAC WONT` for that option; send `IAC WILL` three times and assert each inflated reply is `IAC DONT`; send `IAC DONT` and `IAC WONT` and assert silence for 200 ms. `Map.has_key?(Connection.info(conn).options, 85)` is false, and the same for `87`. Assert no `{:alchemy_mccp, _, _, _}` for `85`, `87`, `99`, or the sibling SB. (e) `max_output_queue_bytes: 32_768`, stall the test transport, and push `{:text, chunk}` at most 5_000 times. Each chunk is 16_384 bytes from `:crypto.strong_rand_bytes/1` with every `0xFF` replaced by `0x00`, so the bytes are poorly compressible and NVT does not double an `0xFF`. Assert `Connection.push/2` returns `{:error, :slow_client}` before the 5_000th iteration, then `await_closed`. Reaching 5_000 without `:slow_client` fails the test. The limit still applies while the transform is active. |

Finish with `MIX_ENV=test mix compile --warnings-as-errors` passing (this proves A1). Every new test fails. The `:core_finish` tests fail inside `mccp_lifecycle_test.exs` because core does not call `finish/1` yet. The Deflate unit case and the other new tests fail because the handler and deflate modules are missing. Commit the red tests with the scaffold.

### Task 2. Finish an outgoing transform before the bytes that follow it
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy/protocol/transform.ex, apps/alchemy_core/lib/alchemy_core/connection/output_queue.ex, apps/alchemy_core/lib/alchemy_core/connection/negotiation.ex, apps/alchemy_core/lib/alchemy_core/connection.ex, apps/alchemy_core/test/output_queue_finish_test.exs
**Covers:** S5

This task starts from the core on `main` after the controller merges `main` (T9 PR #65 and T12 PR #69). If T9 #65 or T12 #69 is not on `main` when Task 2 is due, the dev stops and asks the controller before starting Task 2. Implement the core finish hook under "Core changes and merge risk" and "Decision: the zlib stream lives in the queue's transform state". Do not edit `handler.ex`, `encoder.ex`, `parser.ex`, `gate/4`, or any Task 1 test. Do not change `close_transport/1`. Do not thread a returned state into the idle-timeout `handle_info/2`, the oversize `:disconnect` arm, the `enqueue/2` overflow arm, or the idle close inside `maybe_finish_close/1`.

`set_transform/2` order when a transform is already installed: call `finish/1` only if `Code.ensure_loaded?(module)` and `function_exported?(module, :finish, 1)`; store `transform: nil`; `push/2` the trailer so it is not passed through a transform; then store the caller's new transform. An empty trailer uses the existing size-0 push and writes nothing. On overflow, leave the transform cleared and return `{:overflow, queue}`. The trailer bytes are the ones `push/2` refused to append. Both callers unwrap both returns, as "Core changes and merge risk" specifies: `apply_ops/2` continues on `{:ok, queue}` and takes the existing slow-client stop on `{:overflow, queue}`; `maybe_finish_close/1` returns `{:ok, state}` on `{:ok, queue}` while the trailer is in flight, closes on the later idle `:sent` once `transform` is `nil`, and on `{:overflow, queue}` closes immediately with `{:shutdown, :slow_client}`. Pass `{:frames, _}` through `apply_ops/2` untouched, and leave `call/5`'s frames handling as T9 wrote it.

`owned/6`'s negative `:yes` arm calls `call/5` with an empty initial op list and runs the reply through `place_negative_reply/2`. A `{:frames, _}` in that list stays after the reply. No other clause in `owned/6` changes. Leave both `:wantno` arms as T12 left them.

`release_transform/1` calls `finish/1` when a transform is installed and drops the trailer. It is a no-op when `transform` is `nil`. Both `terminate/2` clauses call it. The `session_started: true` clause keeps the session `terminate/2` call inside `try` and releases in `after`.

`apps/alchemy_core/test/output_queue_finish_test.exs` is a direct `OutputQueue` test, with a transform module whose state is `%{calls: n, notify: pid}` and whose `finish/1` sends `{:finished, n}`. Build the queue with `OutputQueue.new/2` and a `Handle` whose adapter records `send/2`. Assert: `set_transform(queue, nil)` on an installed finish-exporting transform calls `finish/1` once, the bytes given to `send/2` are the trailer and not a transformed trailer, and the returned `{:ok, queue}` has `transform: nil`. A second `set_transform(nil)` sends no `{:finished, _}`. `set_transform(queue, {Other, nil})` finishes the old module before storing `Other`. A trailer larger than `limit` returns `{:overflow, queue}` with `transform: nil`, one `{:finished, 1}`, and no `send/2` of that trailer.

Do not edit Task 1 tests. From the umbrella root, with `.env.worktree` sourced, run `mix test apps/alchemy_mccp/test/mccp_lifecycle_test.exs --only core_finish`. The ordering test and the five-path finish-count test must pass. The Deflate unit case is not in that tag and stays red until Task 3. The other tests in that file stay red until Task 3. Also run `apps/alchemy_core/test/output_queue_finish_test.exs`, `apps/alchemy_core/test/connection_negotiation_test.exs`, `apps/alchemy_core/test/protocol_pipeline_test.exs`, and `apps/alchemy_core/test/backpressure_test.exs`. S15 stays green: raw `IAC WILL 231`, then bracketed `"b"`. Run `MIX_ENV=test mix compile --warnings-as-errors`. `TestFinish` still has no `@behaviour` and no `@impl`, so that compile stays clean after `finish/1` is optional.

### Task 3. Implement the MCCP handler, deflate transform, and manifest
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2
**Files:** apps/alchemy_mccp/lib/alchemy_mccp/handler.ex, apps/alchemy_mccp/lib/alchemy_mccp/deflate.ex, apps/alchemy_mccp/lib/alchemy_mccp/manifest.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9

Implement `AlchemyMccp.Manifest`, `AlchemyMccp.Handler`, and `AlchemyMccp.Deflate` per "Package and interfaces" and the negotiation table. `init/1` offers with `QMethod.request(q, :us, 86, :enable)` and returns `[{:will, 86}]` when `:offer` is true. Open zlib only on the connection process, only when a `DO 86` has just made `:us` `{:yes, _}`, and only with `:zlib.deflateInit/1`. `transform/2` uses `:sync`. `finish/1` uses `:finish`, then `deflateEnd`, then `close`, and returns `{trailer, %{z: nil}}`. The `%{z: nil}` clause returns `{[], %{z: nil}}` and does not call `:zlib`. The direct case in `mccp_transform_test.exs` is the check: the first call's trailer satisfies `inflateEnd`, the second call returns `{[], %{z: nil}}`, and a `:zlib` trace around the second call is empty.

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
- **`finish/1` on the wrong process, or twice.** The stream's controlling process is the connection. `deflate` from the test process raises `:not_on_controlling_process`. A second `:zlib.close/1` raises `:not_initialized`. `set_transform/2` stores `transform: nil` before `terminate/2`, and `release_transform/1` is a no-op on that queue, so a graceful finish and the following terminate do not both close. S5 counts `{:finished, n}`: one after `DONT`, none after the later session stop and peer close, and one across each of normal stop, peer close, transport error, overflow, and a raising session `terminate/2`. The Deflate case traces the second `finish/1` and expects no `:zlib` call. S5's `CaptureLog` assertion is the double-close guard on the real stream.
- **`inflateEnd` without the trailer.** Sync-flushed chunks inflate, and `inflateEnd` raises `:data_error` until the trailer arrives. S4 must not call `inflateEnd`. S5 calls it only after the trailer. Peer `:closed` is the case where the trailer is absent on purpose.
- **Trailer raced by socket shutdown.** `ThousandIsland.send/2` only posts `{:alchemy_write, ref, bytes}`. `close/1` shuts the socket in the same turn, so finishing inside `close_transport/1` drops the trailer. `maybe_finish_close/1` enqueues the trailer with `set_transform(queue, nil)` and returns `{:ok, state}` while that write is in flight. The next `:sent` finds the queue idle and the transform clear, and only then calls the unchanged `close_transport/1`. A graceful session stop and a `DONT` deliver the trailer. Idle timeout, oversize, overflow, peer close, and transport error call `release_transform/1` from `terminate/2` and do not deliver a trailer. A brutal kill skips `terminate/2` and relies on process-owned resource reclamation. Do not add a second in-flight write.
- **Other handlers' `DONT` replies stay compressed while MCCP is on.** `place_negative_reply/2` moves a reply only when that same call clears the transform. An EOR or baseline `DONT` does not clear MCCP's transform, so that `WONT` stays inside the stream. S7 covers baseline replies while MCCP is active.
- **First encoder wins, and MCCP must not win.** `encode/2` returns `:pass`, so core NVT-encodes `{:text, _}` and `{:prompt, _}` and the transform then deflates those bytes. An `encode/2` that returned `{:ok, _, _}` would skip NVT and still be deflated, and a `0xFF` in the text would not be doubled.
- **Sibling option numbers.** The fixture uses `201` because T9, T10, and T12 are not in this worktree. Replacing it with a real plugin must keep "MCCP answers only 86".
- **Release contents.** Whether the `alchemy` release includes `:alchemy_mccp` and `:alchemy_telnet`, and whether either is enabled by default, is the same product decision T6 and T16 left open. This plan does not change the release.
- **README and core merge.** The new subsection is the only README edit. The core diff is the function list in "Core changes and merge risk". `handler.ex` is untouched so it does not collide with T9/T12's behaviour edits. T9's `{:frames, _}` op passes through `apply_ops/2` and stays after a refusal `place_negative_reply/2` moved. T12's `:wantno` arms are not edited. The conflict that remains is the negative `:yes` arm of `owned/6` and the new helper under it. Task 2 is dispatched only after the controller has merged `main`.
- **Assumption A1 fails.** If `AlchemyCore.TestPipeline` is not on the plugin test path, copy the driver into `apps/alchemy_mccp/test/support` instead of changing core's test support.
- **Port contention (A2).** S8 binds `MUD_PORT`. The precheck makes a busy port fail immediately. Do not point S8 at port `0`, and do not write a literal port into the test.

## Unresolved

- Whether the `alchemy` release should include `:alchemy_mccp` (and the `:alchemy_telnet` beams it calls) and whether either plugin should be enabled by default. Both stay out of this task.
