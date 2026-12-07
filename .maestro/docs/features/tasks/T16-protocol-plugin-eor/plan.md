# Plan: Protocol plugin: EOR
**Status:** Approved
**Task:** T16 Protocol plugin: EOR (#16)
**PRD:** GitHub issue #16@b44981a

## Global constraints

Source of truth: approved `qa-plan.md` @ `8110c16` (AC1–AC8, S1–S8). There is no PRD, architecture doc, or UX doc. Every scenario is automated, and none is user-facing. No UX document, seed data, sign-off accounts, flags, or `.maestro/signoff/*.local.json` are needed. The repository's idempotent `bin/setup` is the only setup step. It provisions local Postgres from `.env.worktree`. EOR has no migrations and no accounts.

**Scope.** Add a new umbrella app, `apps/alchemy_eor`. It is a T2 plugin that registers one `:protocol_handlers` handler owning End of Record (option 25, RFC 885). `IAC EOR` is the command byte 239. The handler negotiates with `AlchemyTelnet.QMethod` from the existing `alchemy_telnet` app. Do not modify `apps/alchemy_telnet`.

**Core prompt marker (AC4).** The one core change is in `AlchemyCore.Connection.encode/2`. Today an outbound message is offered to each handler's `encode/2`. The first `{:ok, iodata, state}` wins. If every handler returns `:pass`, `{:text, iodata}` is NVT-encoded with `AlchemyCore.Telnet.Encoder.escape/1` and any other message is logged and dropped. Add a sibling fallback so an unclaimed `{:prompt, iodata}` uses that same `escape/1` call and is not dropped. Do not append `IAC EOR` in core. The existing `Alchemy.Protocol.Handler.encode/2` callback is the handler hook: it already runs before the fallback. No new callback.

Out of scope:

- any other change under `apps/alchemy_core/lib/**`. `AlchemyCore.Telnet.Parser`, `AlchemyCore.Telnet.Encoder`, `AlchemyCore.Connection.Negotiation`, `Alchemy.Protocol.Handler`, `AlchemyCore.TcpListener`, and `AlchemyCore.Notifier.Delivery` stay as they are;
- any change under `apps/alchemy_telnet/**`, `config/**`, or the root `mix.exs` releases;
- turning the plugin on by default;
- a notifier JSON shape for prompts. `presentation_frame/1` still accepts only `%{"text" => text}` and pushes `{:text, text}`. Callers that need a mark use `{:prompt, iodata}` from a session return or `Connection.push/2`.

### Verified project facts

Checked on this worktree at `8110c16`. These describe the current code. They are not proposals.

- `Alchemy.Protocol.Handler.encode/2` is `{:ok, iodata, state} | :pass`. `output_transform/1` is the only optional callback. `AlchemyTelnet.Handler.encode/2` always returns `:pass`.
- `AlchemyCore.Connection.encode/2` (`connection.ex`, the private function that `enqueue_messages/2` calls) walks handlers in order. `{nil, {:text, text}}` calls `Encoder.escape(text)`. `{nil, _}` logs and drops the message. Nothing in this repo pushes `{:prompt, _}`.
- `Encoder.escape/1` doubles `0xFF`, sends a bare `CR` as `CR NUL`, sends a bare `LF` as `CR LF`, and keeps an existing `CR LF`. It is pure and per message. `Encoder.command/2` builds WILL/WONT/DO/DONT and subnegotiation only. It has no EOR constructor.
- `Parser` emits `{:command, byte}` for any `IAC` command that is not WILL, WONT, DO, DONT, or SB (`parser.ex`, the `:iac` clause that is not a verb). Byte 239 is already that path. `telnet_parser_test.exs` covers NOP (241) and does not mention 239. `decode/2` runs for command events; if every handler returns `:pass`, the connection emits no session frame (`connection.ex` `decode/2`).
- `Negotiation.inbound/3` does not call the handler for a positive verb on a `:yes` side, or for a negative verb on a `:no` side. A negative verb on a `:yes` side sets `:no`, queues the matching `WONT` or `DONT`, then calls the handler. `emit_one/2` drops a negative verb when that side is already `:no`, so a handler that also returns the negative verb does not put a second copy on the wire. An owned positive verb on `:no` sets `:requested`, calls the handler, and sends one refusal if the handler leaves the side `:requested`.
- `AlchemyTelnet.QMethod` is pure. `:us` is the WILL/WONT side (core's `:local`). `:him` is the DO/DONT side (core's `:remote`). `request/4`, `inbound/3`, `timeout/3`, and `state/3` are the exported API. `accept?` is consulted only for a positive verb from `:no`. `timeout/3` clears `:wantyes` or `:wantno` to `{:no, :empty}` and returns `[]`. The module's moduledoc tells siblings to settle `:wantno` in the same callback, because core has no `WANTNO`.
- `PluginLoader.load/1` reads `:plugin_manifest` from each configured app. `PluginSupervisor` passes `Application.get_env(:alchemy_runtime, :plugins, [])`. That list is `[]` in committed config. `apps/alchemy_runtime/test/plugin_list_test.exs` asserts it.
- `AlchemyCore.TcpListener` resolves `:protocol_handlers` keys through `PluginRegistry` and appends `:handlers`. Registration `metadata` is the handler's `init/1` argument. The committed listener session is `AlchemyCore.Session.Noop`, which returns no output.
- In `:test`, `config/runtime.exs` binds the application listener to port `0` and sets `:alchemy_core, :mud_port` from `MUD_PORT`. `MUD_PORT` and `DB_PORT` are required, have no default, and come from `.env.worktree`. Never hard-code a port, including the example value written in the QA plan.
- `AlchemyCore.DependencyGraphTest` forbids `:alchemy_web`, `:alchemy_runtime`, `:phoenix`, and the `alchemy_protocol_*` prefix. It does not mention `:alchemy_eor`. S1 checks that on the plugin side, the same way T6 checks `:alchemy_telnet`.
- `apps/alchemy_core/mix.exs` depends on Ecto, Postgrex, telemetry, and Thousand Island only. `apps/alchemy_telnet/mix.exs` depends on `{:alchemy_core, in_umbrella: true}` only.
- `apps/alchemy_telnet/test/support/test_peer.ex` is the live-boot pattern: a `:peer` with the parent's code path, a copied application env, `plugins` set last, `ensure_all_started(:alchemy_core)`, and `:peer.stop/1` in `after`.
- `README.md` has `## Telnet socket server` and `### Baseline Telnet options`. It has no EOR subsection. Sessions T9 (MTTS), T10 (NAWS), and T12 (ECHO) edit their own README subsections and may add their own hooks in `alchemy_core`. This task's core diff stays inside `connection.ex`, and its README diff is only the new subsection.

### Assumptions to verify (Task 1)

- **A1.** An `in_umbrella` dependency compiles in the parent's `MIX_ENV`, so `AlchemyCore.TestPipeline` and `AlchemyTelnet.QMethod` are on the code path when `apps/alchemy_eor` tests run. Task 1 proves it with `MIX_ENV=test mix compile --warnings-as-errors` and a test that calls both.
- **A2.** Umbrella `mix test` runs one app at a time, so S7 and any core test that binds `MUD_PORT` do not listen together. S7 still prechecks that the port is free and fails with a clear message when it is not.

### Decision: unclaimed `{:prompt, iodata}` is NVT text, and EOR is a handler suffix

`Connection.push/2` and session output accept `{:prompt, iodata}` beside `{:text, iodata}`.

In `encode/2`, keep the handler walk unchanged. Add one fallback clause next to the text clause:

```elixir
{nil, {:text, text}} ->
  {Encoder.escape(text), state}

{nil, {:prompt, text}} ->
  {Encoder.escape(text), state}
```

`{:text, iodata}` stays byte-identical. A prompt no handler claims is the same bytes `escape/1` would emit for that iodata, with no `IAC EOR`. A handler that returns `{:ok, iodata, state}` still replaces the fallback, so the EOR plugin can append `<<255, 239>>` after it has escaped the prompt text itself. The marker is not passed through `escape/1`. Passing the whole chunk through `escape/1` would double the `255`.

The EOR handler returns `:pass` for `{:prompt, _}` unless its Q-method `:us` side for option 25 is `{:yes, _}`. Core then encodes the prompt once. It always returns `:pass` for `{:text, _}` and for every other message, including a prompt while the option is `:no`, `:wantyes`, or `:wantno`.

Rejected: a new optional callback such as `encode_prompt/2`. `encode/2` already sees every outbound message before the fallback. A second callback would change the behaviour and give two places to encode one message.

Rejected: collapsing `:text` and `:prompt` into one pattern. A separate clause leaves the existing text clause untouched so a sibling hook in the same function conflicts on a smaller diff.

Rejected: appending `IAC EOR` inside `Encoder.escape/1` or `Encoder.command/2`. The marker depends on option state the encoder does not have, and it would change encoding for every plugin.

Rejected: teaching `AlchemyCore.Notifier.Delivery.presentation_frame/1` a prompt payload in this task. The QA scopes the marker at the connection. The notifier allowlist stays text-only.

### Decision: the EOR app depends on `alchemy_telnet` and core does not depend on the EOR app

`apps/alchemy_eor/mix.exs` depends on `{:alchemy_core, in_umbrella: true}` and `{:alchemy_telnet, in_umbrella: true}`. The handler calls `AlchemyTelnet.QMethod` directly. `apps/alchemy_core/mix.exs` gains no dependency. S1 walks the compiled `:alchemy_core` `.app` application closure and asserts `:alchemy_eor` is absent.

The manifest `requires` list is `[]`. Q-method is a library call, not a plugin-id dependency. Enabling `:eor` does not require the `:telnet` plugin id to be configured.

Rejected: copying the Q-method tables into `alchemy_eor`. AC2 requires the exported helper.

Rejected: `requires: [:telnet]`. That would force the baseline option plugin on whenever EOR is listed. Coexistence is tested by registering both, not by a loader requirement.

### Decision: option 25 is a persistent local option, offered at init

The handler owns `[25]` only. `init/1` receives a keyword list (registration metadata `[]`, or `{AlchemyEor.Handler, opts}`).

- `:offer` defaults to `true`. `true` calls `QMethod.request(q, :us, 25, :enable)` and returns that `{:will, 25}` in the init outs. `false` sends nothing.
- `:notify` is a pid or `nil`, default `nil`.

`negotiate/2` for option 25:

| Event | Call | Reply the helper returns |
|---|---|---|
| `{:do, 25}` or `{:dont, 25}` | `QMethod.inbound(q, event, true)` | DO from `:no` → `{:will, 25}` and `:yes`. DO from `:wantyes` → `[]` and `:yes`. DO from `:yes` → `[]`. DONT from `:yes` → `{:wont, 25}` and `:no`. DONT from `:no` or `:wantyes` → `[]` and `:no`. |
| `{:will, 25}` or `{:wont, 25}` | `QMethod.inbound(q, event, false)` | WILL from `:no` → `{:dont, 25}` and `:him` stays `:no`. WONT from `:no` → `[]`. |
| `{:timeout, 25}` | `QMethod.timeout/3` for `:us`, then for `:him` | `[]`. A timed-out offer becomes `{:no, :empty}`. |
| any other event | none | `[]`, and `q` is unchanged. |

`:him` is never offered, so the second `timeout/3` is a no-op on `:no`. The handler does not request `:disable` itself, so it does not have to settle a `:wantno` it created. Core already sends the `WONT` for a peer `DONT` on a `:yes` side and then suppresses the helper's duplicate `WONT`.

After each owned negotiation event, when `notify` is set, send `{:alchemy_eor, :negotiated, event, AlchemyTelnet.QMethod.state(q, side, 25)}`. `side` is `:us` for DO, DONT, and timeout, and `:him` for WILL and WONT.

`request_offer/1` calls `QMethod.request(q, :us, 25, :enable)` and returns `{:ok, state, outs}`. That is the explicit later server offer. From `:no` it yields `{:will, 25}`. From `:yes` or `:wantyes` the helper sends nothing. The running connection has no renegotiate entry point. S3 drives `request_offer/1` through `Negotiation.emit/2` on the handler state `Negotiation.inbound/3` returns. A future session can call the same function when core grows a way to inject handler outs.

`decode/2` always returns `{:pass, state}`. `{:command, 239}` does not change `q`, does not notify, and does not emit frames. `encode/2` does not change `q`. `output_transform/1` is not defined.

Wire bytes, for tests and the handler:

| Name | Bytes |
|---|---|
| IAC WILL 25 | `<<255, 251, 25>>` |
| IAC WONT 25 | `<<255, 252, 25>>` |
| IAC DO 25 | `<<255, 253, 25>>` |
| IAC DONT 25 | `<<255, 254, 25>>` |
| IAC EOR | `<<255, 239>>` |

Accepted prompt bytes are `Encoder.escape(text)` concatenated with `<<255, 239>>`. Example: `{:prompt, "a\nb"}` becomes `"a\r\nb" <> <<255, 239>>`. `{:prompt, <<255, "a">>}` becomes `<<255, 255, "a", 255, 239>>`. `{:text, "a\nb"}` stays `"a\r\nb"` while the option is `:yes`.

### Package and interfaces

**App.** `apps/alchemy_eor/mix.exs` follows `apps/alchemy_telnet/mix.exs`:

- `app: :alchemy_eor`;
- `elixirc_paths(:test) == ["lib", "test/support"]`;
- `env: [plugin_manifest: AlchemyEor.Manifest]`;
- deps are `{:alchemy_core, in_umbrella: true}` and `{:alchemy_telnet, in_umbrella: true}`.

No `mod:` and no processes. The root `mix.exs` is unchanged. `.formatter.exs` matches telnet (`import_deps: [:alchemy_core]`). `test/test_helper.exs` calls `Alchemy.TestSupport.setup_database!/1` through `apply/3` with `[]`, because this plugin has no migrations. Booting core still needs Postgres on `DB_PORT`.

**Manifest.** `AlchemyEor.Manifest` (`@behaviour Alchemy.Plugin`):

```elixir
%Alchemy.Plugin.Manifest{
  id: :eor,
  version: "0.1.0",
  contract_version: Alchemy.Plugin.contract_version(),
  registrations: [
    %Alchemy.Plugin.Registration{
      type: :protocol_handlers,
      key: :eor,
      owner: :eor,
      module: AlchemyEor.Handler,
      contract_version: Alchemy.Plugin.contract_version(),
      metadata: []
    }
  ]
}
```

`metadata: []` is the `init/1` argument when the listener resolves `:eor`, so the default offer and notify apply. Build the structs with the fields in `Alchemy.Plugin.Manifest` and `Alchemy.Plugin.Registration`.

**Live peer.** `AlchemyEor.TestPeer.with_live_peer/2` copies `test_peer.ex` from telnet and sets `:alchemy_runtime, :plugins` to `[:alchemy_eor]` after the overrides. It does not modify `AlchemyCore.TestPluginStartup`. The S7 override is `port: mud_port` and `connection: [protocol_handlers: [:eor], session: AlchemyEor.TestPromptSession]`. `mud_port` is `Application.fetch_env!(:alchemy_core, :mud_port)`, and the test asserts it equals `String.to_integer(System.fetch_env!("MUD_PORT"))`.

`AlchemyEor.TestPromptSession` implements `Alchemy.Session`. `handle_frame({:line, "go"}, state)` returns `{:ok, state, [{:prompt, ">"}]}`. Any other frame returns no messages. `">"` has no `CR`, `LF`, or `0xFF`, so the accepted wire bytes are `<<?>, 255, 239>>`.

**Sibling fixtures.** `apps/alchemy_eor/test/support/fixtures.ex` holds three handlers, modelled on `AlchemyTelnet.TestSibling`. They own options `201`, `202`, and `203`, accept `DO` with `WILL`, and turn their own `{:subnegotiation, opt, bin}` into a frame. They notify `{:eor_sibling, opt, :negotiated | :decoded, event}`. No MTTS, NAWS, or ECHO plugin is in this worktree. These fixtures stand in for T12, T10, and T9. They deliberately do not use options `0`, `1`, `3`, `6`, `24`, `25`, or `31`, so they do not collide with baseline Telnet or with the option numbers those siblings are expected to own. `24` is TTYPE, the option MTTS is carried on. When a real sibling plugin is available, point S6 at it and keep the assertion that EOR answers only 25. `AlchemyTelnet.Handler` itself is the baseline sibling. It lives in `alchemy_telnet`'s `lib`, so the mix dependency loads it. Do not reference `AlchemyTelnet.TestSibling`. That module is compiled only for the telnet app's tests.

### Invariants

- `apps/alchemy_core/lib/**` changes only in `connection.ex`: the new `{:prompt, iodata}` fallback and the `push/2` documentation that names both shapes. `config/**` is unchanged. `mix.lock` changes only if Mix writes it while adding the app. No new hex dependencies.
- `{:text, iodata}` encoding is unchanged, with or without the EOR handler, and with or without option 25 in `:yes`.
- An unclaimed `{:prompt, iodata}` is `Encoder.escape/1` of that iodata and nothing else.
- `IAC EOR` is appended only by `AlchemyEor.Handler.encode/2`, only for `{:prompt, _}`, and only when `QMethod.state(q, :us, 25)` is `{:yes, _queue}`. The marker is the raw bytes `<<255, 239>>` after the escaped text.
- The handler never answers, consumes, or mutates events for any option other than 25. `decode/2` does not consume `{:command, 239}`.
- `alchemy_core`'s compiled `.app` graph never reaches `:alchemy_eor`.
- `apps/alchemy_telnet/**` is not in the diff.
- Core test edits are additive. Task 1 adds S5 cases to `telnet_parser_test.exs` and the unclaimed-prompt case to `protocol_pipeline_test.exs`. It does not change an existing assertion.
- Every existing T29, T2, T3, T32, and T6 test stays green.
- No hard-coded port. S7 reads `MUD_PORT`. Every other test uses `AlchemyCore.TestPipeline` `:test_transport` or does not bind a port.
- The README diff is the new `### End of Record (EOR)` subsection only.

### Commands and setup

From the umbrella root:

1. `bin/setup`.
2. `set -a; . ./.env.worktree; set +a; mix test`.
3. `MIX_ENV=test mix compile --warnings-as-errors`.
4. `mix format --check-formatted`.

`mix test` is the full suite. Postgres on `DB_PORT` is required because booting `:alchemy_core` starts `Alchemy.Repo`. No seed data is loaded. After Task 1, every new scenario test is red except the parser pins described in that task. Later tasks run the focused tests they turn green. Task 3 runs the full suite. Do not weaken Task 1 tests to make a later task pass.

## Waves

Four waves. Task 1 is alone in wave 1. Wave 2 is only the core fallback, so a sibling session editing another core file does not share this diff. The plugin implementation depends on that fallback and is the next wave. The README task is last, and it is the only task that touches `README.md`.

### Task 1. Scaffold `apps/alchemy_eor` and write failing tests for S1–S8
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_eor/mix.exs, apps/alchemy_eor/.formatter.exs, apps/alchemy_eor/test/test_helper.exs, apps/alchemy_eor/test/support/fixtures.ex, apps/alchemy_eor/test/support/test_peer.ex, apps/alchemy_eor/test/support/prompt_session.ex, apps/alchemy_eor/test/eor_registration_test.exs, apps/alchemy_eor/test/eor_negotiation_test.exs, apps/alchemy_eor/test/eor_prompt_test.exs, apps/alchemy_eor/test/eor_command_test.exs, apps/alchemy_eor/test/eor_sibling_coexistence_test.exs, apps/alchemy_eor/test/eor_live_boot_test.exs, apps/alchemy_eor/test/eor_core_regression_test.exs, apps/alchemy_core/test/telnet_parser_test.exs, apps/alchemy_core/test/protocol_pipeline_test.exs, mix.lock
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8

Create the app skeleton under "Package and interfaces". Add no `lib/` modules. Tests reach `AlchemyEor.Manifest`, `AlchemyEor.Handler`, and `AlchemyEor.Handler.request_offer/1` through `Module.concat/1` and `apply/3`, so `MIX_ENV=test mix compile --warnings-as-errors` passes while those tests fail at runtime. This is the T6 Task 1 pattern. Commit `mix.lock` only if Mix changed it.

`eor_prompt_test.exs` tags the unclaimed-prompt test `@tag :core_prompt`. That test does not call the EOR handler. It fails today because `{:prompt, _}` is dropped. Add the same fallback assertion to `apps/alchemy_core/test/protocol_pipeline_test.exs`: default handlers, `Connection.push(conn, {:prompt, "a\nb"})` yields exactly `"a\r\nb"`. That test fails today for the same reason. Do not change an existing assertion in that file. The new `telnet_parser_test.exs` cases pin the current parser and are expected to pass at the end of this task. S5 stays red overall because `eor_command_test.exs` fails until the handler exists. Do not change the parser to make those cases fail.

Use `AlchemyCore.TestPipeline` `:test_transport` unless the row says otherwise. Default session is `{AlchemyCore.TestSession, notify: self()}`. A handler started with the default `:offer` emits `IAC WILL 25` during `init/1`. Drain that chunk with `TestPipeline.recv/1` before sending client bytes. One flush is one recv on the test transport.

| Id | Assertions |
|---|---|
| S1 | `manifest/0` has `id: :eor`, `version: "0.1.0"`, and `contract_version == Alchemy.Plugin.contract_version()`. `AlchemyCore.PluginLoader.load([:alchemy_eor])` returns `{:ok, snap}` with one `:protocol_handlers` registration: `key: :eor`, `owner: :eor`, `module` the handler, and `options/0 == [25]`. Walk `Application.app_dir(:alchemy_core, "ebin/alchemy_core.app")` and its transitive `:applications` closure, as `dependency_graph_test.exs` does. Assert `:alchemy_eor` is absent. Also call `AlchemyTelnet.QMethod.new/0` so A1 fails at compile or load time if the telnet beam is missing. |
| S2 | Keep a shadow `AlchemyTelnet.QMethod` in the test and apply the same `request/4` and `inbound/3` calls the handler table specifies. After each step, `Connection.info(conn).options[25]` matches core, and the notify tuple's state equals `QMethod.state/3` on the shadow. Case A, default offer: recv exactly `IAC WILL 25` before any write. Send `IAC DO 25`. Assert no further bytes within 200 ms, `options[25].local == :yes`, and notify `{:alchemy_eor, :negotiated, {:do, 25}, {:yes, :empty}}`. Send `IAC DO 25` twice more and assert silence for 200 ms. Case B, `offer: false`: send `IAC DO 25` and recv exactly `IAC WILL 25`, then silence on a duplicate. Shadow state ends `{:yes, :empty}` on `:us`. |
| S3 | Default offer, drain `IAC WILL 25`. (a) Refusal while the offer is pending: send `IAC DONT 25` before any `DO 25`, while local is `:wantyes`. Assert silence for 200 ms, `options[25].local == :no`, and notify `{:alchemy_eor, :negotiated, {:dont, 25}, {:no, :empty}}`. A second `IAC DONT 25` is silent. (b) Disable after acceptance, on a fresh connection: drain `IAC WILL 25`, send `IAC DO 25`, assert silence and `options[25].local == :yes`, then send `IAC DONT 25` and recv exactly one `IAC WONT 25`. Assert local `:no` and notify `{:no, :empty}` on `:us`. A further `IAC DONT 25` is silent. Send `IAC WILL 25` three times and recv exactly `IAC DONT 25` each time. Send `IAC WONT 25` and assert silence. No test step receives an unsolicited `IAC WILL 25`. Timeout: open with `negotiation_timeout_ms: 50`, drain `IAC WILL 25`, and `assert_receive` `{:alchemy_eor, :negotiated, {:timeout, 25}, {:no, :empty}}` within 500 ms. Then send `IAC DO 25` and recv exactly `IAC WILL 25`. Push `{:prompt, "a"}` and assert the recv is `"a" <> <<255, 239>>`. Fresh offer, on `AlchemyCore.Connection.Negotiation` rather than the socket: `init` with `offer: true`, `Negotiation.new(handlers, 60_000)`, `Negotiation.emit/2` of the init outs, then `inbound` of `{:dont, 25}` while local is `:wantyes`. That `DONT` produces no `{:send, _}` op and leaves local `:no`. The large `timeout_ms` keeps a stray timer from firing in the test process. Then `request_offer/1` on the returned handler state and `emit` those outs. Assert the new op's bytes are `IAC WILL 25`. `inbound` of `{:do, 25}` then leaves local `:yes`, the helper reply empty, and the shadow `{:yes, :empty}`. |
| S4 | `@tag :core_prompt`: handlers are the pipeline default (`AlchemyCore.TestProtocol.Line` only). `Connection.push(conn, {:prompt, "a\nb"})` yields exactly `"a\r\nb"` and a following recv times out at 200 ms. No byte `239`. The other tests use `[{handler, notify: self()}]`. Drain `IAC WILL 25`. Push `{:text, "a\nb"}` and `{:prompt, "a\nb"}` and assert each recv is exactly `"a\r\nb"`. Send `IAC DO 25` and assert silence. Push `{:text, "a\nb"}` and assert `"a\r\nb"` again. Push `{:prompt, "a\nb"}` and assert `"a\r\nb" <> <<255, 239>>`. Push `{:prompt, <<255, "a">>}` and assert `<<255, 255, "a", 255, 239>>`. Send `IAC DONT 25`, recv exactly `IAC WONT 25`, push `{:prompt, "a\nb"}`, and assert `"a\r\nb"` with no `239`. |
| S5 | In `telnet_parser_test.exs`, add cases beside the existing command test and do not edit that test. One chunk `<<"left", 255, 239, "right\r\n">>` yields `[{:command, 239}, {:line, "leftright"}]`. The same bytes split between `255` and `239` yield the same events. `"left\r\n" <> <<255, 239>> <> "right\r\n"` yields `[{:line, "left"}, {:command, 239}, {:line, "right"}]`. `eor_command_test.exs`: default EOR handler, drain `IAC WILL 25`, record `Connection.info(conn).options[25]`. Write `<<"left", 255, 239, "right\r\n">>`. Assert one `{:session_frame, _, {:line, "leftright"}}`, no frame that contains `239`, the same option map afterwards, and no `{:alchemy_eor, _, _, _}`. Repeat with the `IAC` and `239` in separate `TestPipeline.send_bytes` calls and assert the same line. |
| S6 | Handlers, in order: `AlchemyTelnet.Handler`, the EOR handler with `notify: self()`, and the three fixtures with `notify: self()`. Drain the initial `IAC WILL 25`. Send `IAC DO 3` and recv exactly `IAC WILL 3`. Send `IAC DO 201` and recv exactly `IAC WILL 201`, plus the fixture's negotiated notify. Send `IAC SB 201`, `"a"`, `IAC IAC`, `"b"`, `IAC SE` and assert the fixture frame payload is `<<"a", 255, "b">>`. Send `IAC DO 25` and assert no further negotiation bytes within 200 ms and `options[25].local == :yes`. After `WILL 201`, assert `options[201].local == :yes`. Assert no `{:alchemy_eor, _, _, _}` for options 0, 3, 6, 201, 202, or 203. Repeat one `DO` and one SB for options `202` and `203`, and assert `options[202].local == :yes` and `options[203].local == :yes` after each `WILL`. |
| S7 | `async: false`. Read `mud_port`, assert it equals `System.fetch_env!("MUD_PORT")` parsed as an integer, then listen and close to precheck that it is free. `with_live_peer` as specified above. Assert `ensure_all_started` returned `{:ok, _}` and the listener pid is alive. From the parent, `:gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)`. Read the socket by looping `:gen_tcp.recv(socket, remaining, 2_000)` until the buffer length equals the expected count. Do not pass `0` as the length, and do not treat one recv as the whole reply. The offer is 3 bytes, `<<255, 251, 25>>`. Send `<<255, 253, 25>>`, then `"go\r\n"`. The prompt is 3 bytes, `<<?>, 255, 239>>`, read with the same loop. Close the socket. The `after` in the helper stops the peer. |
| S8 | Handlers: EOR with notify, the fixture for option `201` with notify, and `AlchemyCore.TestSession`. Do not include `AlchemyCore.TestProtocol.Line`. Drain `IAC WILL 25` on every connection first. (a) Split `IAC DO 25` and `IAC SB 201 "a" IAC IAC "b" IAC SE` one byte per write, and assert the same replies and the same sibling frame as an unsplit control. On both connections assert `options[25].local == :yes`. (b) Write `"x" <> <<255, 255>> <> "y\r\n"` and assert `{:session_frame, _, {:line, <<"x", 255, "y">>}}`. (c) `max_frame_bytes: 1_024`, `oversize_policy: :truncate`, and a 4 KiB SB body for option `201`. Assert one frame whose payload is 1 024 bytes, then `"still here\r\n"` becomes `{:line, "still here"}`. Alongside that, `oversize_policy: :disconnect` with EOR registered, the same cap, and an SB body for option `201` that passes the cap without a terminator. Assert `TestPipeline.await_closed/1` reports the connection closed and that no sibling frame is delivered. (d) Send `IAC DO 99` three times and recv exactly `IAC WONT 99` each time. Send `IAC WILL 99` three times and recv exactly `IAC DONT 99` each time. Send `IAC DONT 99` and `IAC WONT 99` and assert silence for 200 ms. Assert no `{:alchemy_eor, _, _, _}` for option `99` or for the sibling SB. |

Finish with `MIX_ENV=test mix compile --warnings-as-errors` passing (this proves A1). Every new test fails except the added parser cases. Commit the red tests with the scaffold.

### Task 2. Encode an unclaimed prompt as NVT text
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy_core/connection.ex
**Covers:** S4

Change only `AlchemyCore.Connection`. In the private `encode/2`, add the `{nil, {:prompt, text}}` clause specified under "Decision: unclaimed `{:prompt, iodata}`", calling the existing `Encoder.escape/1`. Leave the `{nil, {:text, text}}` clause and the handler walk as they are. Extend the `push/2` `@doc` so it states that an unclaimed `{:text, iodata}` or `{:prompt, iodata}` is NVT-encoded and that any other unclaimed message is dropped. Do not mention option 25, `IAC EOR`, or `alchemy_eor` in this module.

Do not edit Task 1 tests, `encoder.ex`, `parser.ex`, `negotiation.ex`, the handler behaviour, the notifier, or the listener. From the umbrella root, with `.env.worktree` sourced, run `mix test apps/alchemy_eor/test/eor_prompt_test.exs --only core_prompt`. That test must pass. The other tests in that file stay red until Task 3. Also run `apps/alchemy_core/test/telnet_parser_test.exs` and `apps/alchemy_core/test/protocol_pipeline_test.exs`. The new test in `protocol_pipeline_test.exs` is the core half of S4: default handlers, and `Connection.push(conn, {:prompt, "a\nb"})` equals `"a\r\nb"`. It must pass with the rest of that file. Run `MIX_ENV=test mix compile --warnings-as-errors`. `{:text, _}` bytes in those suites must be unchanged.

### Task 3. Implement the EOR handler and manifest
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2
**Files:** apps/alchemy_eor/lib/alchemy_eor/handler.ex, apps/alchemy_eor/lib/alchemy_eor/manifest.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8

Implement `AlchemyEor.Manifest` and `AlchemyEor.Handler` per "Package and interfaces" and the negotiation table. `encode/2` is the only place that appends `<<255, 239>>`, and only for a `{:prompt, iodata}` whose `:us` side is `{:yes, _}`. Build that iodata as `[AlchemyCore.Telnet.Encoder.escape(text), <<255, 239>>]`. Every other `encode/2` clause returns `:pass`, so Task 2's fallback encodes prompts that are not yet accepted and ordinary `{:text, _}` after acceptance. `decode/2` returns `{:pass, state}` for `{:command, 239}` and for every other event.

Call `AlchemyTelnet.QMethod` for every option-25 transition, including timeout. Do not reimplement the tables. Do not edit `apps/alchemy_telnet`, `apps/alchemy_core`, `config`, or Task 1 tests. A failing S2, S3, or S4 is a handler bug, not a reason to loosen the test or to change core negotiation.

Run `bin/setup` if the database is not already up, then `set -a; . ./.env.worktree; set +a; mix test`, `MIX_ENV=test mix compile --warnings-as-errors`, and `mix format --check-formatted`. All of S1–S8 and the existing suite must pass.

### Task 4. Document the EOR subsection
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 2, 3
**Files:** README.md
**Covers:** S1, S4, S7

Add `### End of Record (EOR)` at the end of `## Telnet socket server`, after `### Baseline Telnet options`. Insert only that subsection. Do not edit the baseline subsection, the NVT paragraph, or any other heading. Sibling tasks own their own subsections.

The subsection should cover:

- the `apps/alchemy_eor` app, plugin id `:eor`, registration key `:eor`, and option 25;
- how to enable it: add `:alchemy_eor` to `config :alchemy_runtime, :plugins` and `:eor` to `connection: [protocol_handlers: [...]]`. It is off by default. `:alchemy_telnet` must be on the code path because the handler calls `AlchemyTelnet.QMethod`. Core does not depend on `:alchemy_eor`;
- the default `WILL 25` offer, acceptance by `DO 25`, silence on a duplicate `DO`, one `WONT 25` on `DONT 25` once accepted, silence on `DONT 25` while the offer is still pending, `DONT 25` for an unsolicited `WILL 25`, and silence on `WONT 25` while the remote side is off;
- `{:prompt, iodata}`: unclaimed prompts use the same NVT encoding as `{:text, iodata}`. When local option 25 is `:yes`, this handler claims the prompt and appends `IAC EOR` (`255, 239`) after that encoding. `{:text, _}` never receives EOR. A prompt sent before acceptance or after disable does not either;
- `request_offer/1` as the explicit later offer after a refusal or disable;
- inbound `IAC EOR` stays a core `{:command, 239}` event and does not change option 25;
- the listener port comes from `MUD_PORT`. Do not publish a hard-coded port.

Do not touch code or tests.

## Risks

- **First handler to encode wins.** `encode/2` stops at the first `{:ok, iodata, state}`. An earlier handler that claims `{:prompt, _}` prevents EOR from appending the marker. Sessions should leave prompts unclaimed except for this handler. S4 registers EOR alone. S6 does not push prompts.
- **Helper and core can disagree after a missed timeout.** If `{:timeout, 25}` does not call `QMethod.timeout/3`, the helper can stay `:wantyes` while core is `:no`. A later `DO` would look like a confirmation to the helper and a fresh request to core, and a prompt could gain `IAC EOR` while core's local side is `:no`. Task 3's timeout clause is what keeps those states aligned. S4's pre-accept pushes happen while the offer is still `:wantyes`, so they already require the handler to append EOR only from `:yes`.
- **Marker must not be escaped.** `<<255, 239>>` appended before `escape/1`, or a second escape of the handler's bytes, becomes `IAC IAC` plus `239`. The S4 case `{:prompt, <<255, "a">>}` locks the order: escaped text, then one raw `IAC EOR`.
- **Initial offer shares the socket with later writes.** `init/1` flushes `WILL 25` before the session runs. Tests that forget to drain it will compare a prompt against negotiation bytes. The Task 1 rows say when to drain.
- **Sibling option numbers are not settled here.** Fixtures use `201`, `202`, and `203` because T9, T10, and T12 are not in this worktree. Replacing a fixture with a real plugin must keep "EOR answers only 25". It must not add those options to `options/0`.
- **Release contents.** Whether the `alchemy` release includes `:alchemy_eor` and `:alchemy_telnet`, and whether either is enabled by default, is the same product decision T6 left open. This plan does not change the release.
- **README merge.** The new subsection is the only README edit so it can sit beside T9, T10, and T12 subsections. A core edit outside `connection.ex` would collide with those sessions' hooks for no AC in this task.
- **Assumption A1 fails.** If `AlchemyCore.TestPipeline` is not on the plugin test path, copy the driver into `apps/alchemy_eor/test/support` instead of changing core's test support.
- **Port contention (A2).** S7 binds `MUD_PORT`. The precheck makes a busy port fail immediately. Do not point S7 at port `0`, and do not write a literal port into the test.

## Unresolved

- Whether the `alchemy` release should include `:alchemy_eor` (and the `:alchemy_telnet` beams it calls) and whether either plugin should be enabled by default. Both stay out of this task.
- Whether the notifier's outbound presentation payload should grow a prompt form. `Connection.push/2` accepts `{:prompt, iodata}` either way. The queue's `%{"text" => text}` allowlist is unchanged until a later task.
