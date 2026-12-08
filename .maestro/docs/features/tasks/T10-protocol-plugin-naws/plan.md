# Plan: Protocol plugin: NAWS
**Status:** Approved
**Task:** T10 Protocol plugin: NAWS (#10)
**PRD:** GitHub issue #10@b44981a

## Global constraints

Source of truth: GitHub issue #10 (no acceptance criteria of its own), the decisions in the task brief, and `qa-plan.md` @ `0e440c6` (AC1–AC9, S1–S9). Every scenario is automated, and none is user-facing. No UX document, seed data, sign-off accounts, flags, or `.maestro/signoff/*.local.json` are needed.

**Scope.** Add one umbrella app, `apps/alchemy_naws`. It is a T2 plugin that registers one `:protocol_handlers` handler owning only NAWS, option 31 (RFC 1073). Negotiation goes through `AlchemyTelnet.QMethod`. A valid window update becomes one session frame on the existing pipeline.

Out of scope:

- any edit under `apps/alchemy_core/**` or `apps/alchemy_telnet/**` (parallel ECHO, EOR, and MTTS tasks depend on those trees staying put);
- enabling the plugin in `config/config.exs`, `config/runtime.exs`, or the `alchemy` release;
- a connection-metadata or `Connection.info/1` field for the window;
- server-originated NAWS subnegotiation (the server never sends a window);
- GMCP, MCCP, ECHO, EOR, MTTS, or any option other than 31.

### Verified project facts

Checked on this worktree at `0e440c6`. These describe the current code.

- `Alchemy.Protocol.Handler` callbacks used here: `options/0`, `init/1`, `negotiate/2`, `decode/2`, `encode/2`. `output_transform/1` is optional and this handler does not define it.
- `Connection.decode/2` walks handlers in order and stops at the first `{:frames, frames, state}`, including when `frames` is `[]`. `{:pass, state}` keeps walking. If every handler passes a line, the session receives `{:line, line}`. Any other fully passed event produces no session frame.
- `Connection.handle_frames/2` calls `Alchemy.Session.handle_frame/2` once per frame, in order. `AlchemyCore.TestSession` forwards that as `{:session_frame, conn, frame}` when started with `notify: self()`.
- `Connection.info/1` returns `queued_bytes`, `options` (`%{opt => %{local: state, remote: state}}`), and handler modules. It has no session frames and no place to put a window.
- `Negotiation.inbound/3` refuses an unowned positive verb on every repeat, ignores an unowned negative verb, and does not call the handler for a positive verb on a side that is already `:yes` or for a negative verb on a side that is already `:no`. The handler sees `{:timeout, option}` when an offer timer fires.
- `AlchemyCore.Telnet.Parser` turns `IAC IAC` into a single `0xFF` before it emits `{:subnegotiation, option, payload}`. A stray `IAC` inside SB aborts that SB and decodes the following byte as a normal command. The handler must not unescape again.
- `AlchemyCore.TcpListener` resolves each `:protocol_handlers` key through `PluginRegistry` and calls `init/1` with that registration's `metadata`. `metadata: []` is what `Keyword.get(opts, :notify)` expects.
- `PluginLoader.load/1` returns `{:ok, %{ids, registrations, children}}`. Committed config has `:alchemy_runtime, :plugins` equal to `[]`, which `apps/alchemy_runtime/test/plugin_list_test.exs` asserts.
- In `:test`, `config/runtime.exs` sets `:alchemy_core, :mud_port` from `MUD_PORT` and the listener `port` to `0`. `MUD_PORT` has no default.
- `apps/alchemy_core/test/support` (`AlchemyCore.TestPipeline`, `AlchemyCore.TestSession`, `AlchemyCore.TestProtocol.Line`) is compiled only for `MIX_ENV=test`. `AlchemyCore.DependencyGraphTest` does not forbid `:alchemy_naws`, so S1 checks the core `.app` graph from the plugin side.
- `AlchemyTelnet.QMethod` is a pure module. `:him` is the side we `DO`/`DONT` and the peer answers `WILL`/`WONT`. `request(q, :him, 31, :enable)` emits `{:do, 31}` and moves that side to `:wantyes`. `inbound/3` with `accept?` false refuses a peer enable from `:no`.
- `AlchemyTelnet.TestPeer` is the live-boot pattern: parent code paths, copy of the core/runtime/db env, deep-merge of listener overrides, `:plugins` set last, `ensure_all_started(:alchemy_core)`, always `:peer.stop/1`.
- The default session is `AlchemyCore.Session.Noop`, which discards frames. A live test that only overrides `protocol_handlers` cannot see a NAWS frame.

### Assumptions to verify (Task 1)

- **A1.** An `in_umbrella` dependency is compiled in the parent's `MIX_ENV`, so `AlchemyCore.TestPipeline` and `AlchemyTelnet.QMethod` are available to `apps/alchemy_naws` tests. Task 1 proves it with `MIX_ENV=test mix compile --warnings-as-errors` and a test that references `AlchemyCore.TestPipeline`.
- **A2.** Umbrella `mix test` runs one app at a time, so S9 and the other live-boot tests never bind `MUD_PORT` together. S9 still checks that the port is free and fails with a clear message when it is not.

### Decision: the session frame is `{:naws, %{width: width, height: height}}`

`width` and `height` are each an integer in `1..65535` or the atom `:unknown`. A zero on the wire becomes `:unknown` for that dimension only. `65535` stays `65535`. One frame is the whole window. The session treats the latest frame as the current window.

`decode/2` returns `{:frames, [{:naws, %{width: width, height: height}}], state}` only when the payload is exactly four bytes and `QMethod.state(q, :him, 31)` is `{:yes, _}`. Decode those four bytes as unsigned big-endian 16-bit integers. The handler does not look for `IAC`.

Rejected: `{:naws, width, height}` or `nil` for an unknown side. The map is the documented session value, and `:unknown` stays distinct from a real dimension.

Rejected: keeping a numeric `0`. RFC 1073 uses zero for "could not determine", and AC6 requires unknown rather than a negative or wrapped value.

Rejected: putting the window on `Connection.info/1` or adding a query API. Both would edit `apps/alchemy_core`.

Rejected: emitting `%{width: :unknown, height: :unknown}` on `WONT 31`. That is the same frame as a real 0×0 report. Refusal publishes no frame. Frames already delivered stay delivered. The handler does not keep its own copy of the window.

### Decision: request `DO 31`, and accept only the client's `WILL`

`init/1` always calls `QMethod.request(q, :him, 31, :enable)`. The connection's first bytes are `IAC DO 31`. There is no `:offer` option.

`negotiate/2` calls `QMethod.inbound/3` with `accept?` true for `WILL`/`WONT` and false for `DO`/`DONT`. A client `DO 31` is answered with `IAC WONT 31`. `:us` stays `{:no, :empty}`. The handler never returns a `{:subnegotiation, 31, _}`.

| Event | Side before the call | What the handler returns | Side after |
|---|---|---|---|
| `{:will, 31}` | `:him` `:wantyes` (our `DO` is outstanding) | `[]` | `:him` `{:yes, :empty}` |
| `{:will, 31}` | `:him` `:yes` | handler not called; core stays silent | `:him` `{:yes, :empty}` |
| `{:will, 31}` | `:him` `:no` (after a refusal) | `{:do, 31}` | `:him` `{:yes, :empty}` |
| `{:wont, 31}` | `:him` `:wantyes` | `[]`; no frame | `:him` `{:no, :empty}` |
| `{:wont, 31}` | `:him` `:yes` | `{:dont, 31}`, which core suppresses because it already queued one `DONT` | `:him` `{:no, :empty}`; no new frame |
| `{:wont, 31}` | `:him` `:no` | handler not called | silence |
| `{:do, 31}` | `:us` `:no` | `{:wont, 31}` | `:us` `{:no, :empty}` |
| `{:dont, 31}` | `:us` `:no` | handler not called | silence |
| `{:timeout, 31}` | `:him` `:wantyes` | `[]` from `QMethod.timeout/3` on `:him` and `:us` | both sides `{:no, :empty}`; no frame |

A subnegotiation that arrives before `:him` is `:yes` produces no frame and is not buffered. Clients send the SB after `WILL`. `WILL` and SB in one chunk are safe because `Connection.run_events/2` handles the verb first.

Rejected: an optional `:offer` list, as on `AlchemyTelnet.Handler`. AC2 requires this handler to ask for the window.

Rejected: accepting `DO 31`. This server has no window to report.

The handler does not call `request(..., :disable)` and does not enter `:wantno` on its own, so it does not need the Q-method "finish `:wantno` in the same callback" step.

### Decision: ignore a bad NAWS body, and pass everything else

| `decode/2` event | Result |
|---|---|
| `{:subnegotiation, 31, <<w::16, h::16>>}` while `:him` is `{:yes, _}` | one `{:naws, %{...}}` frame |
| any other `{:subnegotiation, 31, _}` | `{:frames, [], state}` (consumed, no session frame, no raise) |
| `{:line, _}`, `{:command, _}`, `{:subnegotiation, other, _}` | `{:pass, state}` |

`encode/2` always returns `:pass`.

Rejected: `{:pass, state}` for a short or over-long option-31 body. The first `{:frames, _, _}` wins, so passing would let a later handler treat option 31 as its own.

Rejected: decoding the first four bytes of a longer payload. A truncated oversized SB is not a window.

### Decision: S9 uses a peer and a capturing session

S9 follows `AlchemyTelnet.TestPeer`, with `:plugins` set to `[:alchemy_naws]` and this listener override:

```elixir
[port: mud_port, connection: [protocol_handlers: [:naws], session: AlchemyNaws.TestCapture]]
```

`mud_port` is `Application.fetch_env!(:alchemy_core, :mud_port)` and the test asserts it equals `String.to_integer(System.fetch_env!("MUD_PORT"))`. The connect target is that variable. No numeric port appears in the test.

`AlchemyNaws.TestCapture` lives in `apps/alchemy_naws/test/support`. It implements `Alchemy.Session`, stores frames in a named `Agent`, and exposes `start_link/0` and `frames/0`. The peer callback starts the agent before `:gen_tcp.connect` and reads frames with `:peer.call`. Poll for up to one second.

Rejected: observing the window through `Connection.info/1`. That map has no frame.

Rejected: adding `:alchemy_naws` to the committed plugin list. `:test` binds port 0 anyway, `plugin_list_test.exs` requires an empty list, and a default-on protocol plugin is outside this task.

### Package and interfaces

**App.** `apps/alchemy_naws/mix.exs` follows `apps/alchemy_telnet/mix.exs`:

- `app: :alchemy_naws`;
- `elixirc_paths(:test)` is `["lib", "test/support"]`;
- `env: [plugin_manifest: AlchemyNaws.Manifest]`;
- deps are `{:alchemy_core, in_umbrella: true}` and `{:alchemy_telnet, in_umbrella: true}`;
- no `mod:`, no child processes, no hex dependency.

The root `mix.exs` releases stay as they are. Umbrella discovery picks the new directory up from `apps_path`.

**Manifest.** `AlchemyNaws.Manifest` (`@behaviour Alchemy.Plugin`):

```elixir
%Alchemy.Plugin.Manifest{
  id: :naws,
  version: "0.1.0",
  contract_version: Alchemy.Plugin.contract_version(),
  requires: [],
  registrations: [
    %Alchemy.Plugin.Registration{
      type: :protocol_handlers,
      key: :naws,
      owner: :naws,
      module: AlchemyNaws.Handler,
      contract_version: Alchemy.Plugin.contract_version(),
      metadata: []
    }
  ]
}
```

`requires` stays empty. `AlchemyTelnet.QMethod` is a library call, and S9 boots with only `:alchemy_naws` in `:plugins`.

**Handler.** `AlchemyNaws.Handler`:

- `options/0` returns `[31]`.
- `init/1` takes a keyword list. `:notify` is a pid or `nil` (default `nil`). State is `%{q: QMethod.t(), notify: pid() | nil}`. The returned outputs are the single `{:do, 31}` from `QMethod.request/4`.
- `negotiate/2` handles option 31 as in the table above. For any other event it returns `{:ok, state, []}`. When `notify` is set, it sends `{:alchemy_naws, :negotiated, event, {q_state, queue}}` after an owned event. `WILL`/`WONT` report `:him`. `DO`/`DONT` report `:us`. `{:timeout, 31}` reports `:him`.
- `decode/2` and `encode/2` behave as in the decode table.

**Test support.**

- `AlchemyNaws.TestSibling` owns option 201, accepts `DO 201` with `WILL 201`, and returns `{:frames, [{:sibling_sb, bin}], opts}` for `{:subnegotiation, 201, bin}`. Any other subnegotiation is passed through and, when `notify` is set, reported as `{:sibling, :saw, event}` so S7 can see a leaked option-31 body.
- `AlchemyNaws.TestCapture` and `AlchemyNaws.TestPeer.with_live_peer/2` are as in the S9 decision. The peer copies the env of `:alchemy_core`, `:alchemy_runtime`, `:logger`, `:ecto`, `:ecto_sql`, `:postgrex`, and `:db_connection`.

### Invariants

- `apps/alchemy_core/**`, `apps/alchemy_telnet/**`, and `config/**` are untouched. `mix.lock` changes only if Mix rewrites it. No new hex package is added.
- The compiled `:alchemy_core` and `:alchemy_telnet` application graphs do not reach `:alchemy_naws`.
- `options/0` is exactly `[31]`. The handler never answers, consumes, or rewrites an event for another option.
- A window frame is emitted only for an exact four-byte payload while `:him` is `:yes`. Each dimension is `1..65535` or `:unknown`.
- `decode/2` and `negotiate/2` do not raise on a binary payload or an owned verb.
- The handler never emits `{:subnegotiation, 31, _}`.
- S9 reads `MUD_PORT`. Every other test uses `:test_transport` and binds nothing.
- The committed plugin list stays `[]`.
- Existing T2, T3, and T6 tests stay green.

### Commands and setup

From the umbrella root, with `.env.worktree` sourced:

1. `bin/setup` when the worktree database is not already up.
2. `set -a; . ./.env.worktree; set +a; mix test`.
3. `MIX_ENV=test mix compile --warnings-as-errors`.
4. `mix format --check-formatted`.

`test_helper.exs` calls `Alchemy.TestSupport.setup_database!([])` through `apply/3`, the same way `apps/alchemy_telnet` does. NAWS has no migrations. That helper refuses a non-local database and is safe to run more than once. Postgres on `DB_PORT` is required because booting `:alchemy_core` starts `Alchemy.Repo`.

## Waves

Three waves:

1. Task 1 scaffolds the app and writes every failing scenario test, S1–S9.
2. Task 2 implements the manifest and the handler.
3. Task 3 adds the README subsection.

### Task 1. Scaffold `apps/alchemy_naws` and write failing tests for S1–S9
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_naws/mix.exs, apps/alchemy_naws/.formatter.exs, apps/alchemy_naws/test/test_helper.exs, apps/alchemy_naws/test/support/test_peer.ex, apps/alchemy_naws/test/support/fixtures.ex, apps/alchemy_naws/test/naws_registration_test.exs, apps/alchemy_naws/test/naws_negotiation_test.exs, apps/alchemy_naws/test/naws_subnegotiation_test.exs, apps/alchemy_naws/test/naws_malformed_subnegotiation_test.exs, apps/alchemy_naws/test/naws_resize_test.exs, apps/alchemy_naws/test/naws_coexistence_test.exs, apps/alchemy_naws/test/naws_core_regression_test.exs, apps/alchemy_naws/test/naws_live_boot_test.exs, mix.lock
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9

Create the app skeleton under "Package and interfaces": `mix.exs`, `.formatter.exs` (`import_deps: [:alchemy_core]`), and `test_helper.exs`. Add no modules under `lib/`. Tests reach `AlchemyNaws.Manifest` and `AlchemyNaws.Handler` through `Module.concat` and `apply/3`, so `MIX_ENV=test mix compile --warnings-as-errors` passes while every new test fails at runtime.

`test/support/fixtures.ex` holds `AlchemyNaws.TestSibling` and `AlchemyNaws.TestCapture`. `test/support/test_peer.ex` holds `AlchemyNaws.TestPeer.with_live_peer/2`.

Pipeline tests use `AlchemyCore.TestPipeline.open(:test_transport, ...)` and `session: {AlchemyCore.TestSession, notify: self()}`. Every such connection's first bytes are `IAC DO 31` (`<<255, 253, 31>>`); receive that before other assertions. Silence is `assert {:timeout, _} = catch_exit(TestPipeline.recv(wire, 200))`.

| Id | Assertions |
|---|---|
| S1 | `manifest/0` has `id: :naws`, `version: "0.1.0"`, `requires: []`, and `contract_version == Alchemy.Plugin.contract_version()`. `PluginLoader.load([:alchemy_naws])` returns `{:ok, snap}` with one registration: `type: :protocol_handlers`, `key: :naws`, `owner: :naws`, `module` the handler, and `options/0 == [31]`. Walk the compiled `.app` graphs of `:alchemy_core` and `:alchemy_telnet` the way `dependency_graph_test.exs` does, and assert `:alchemy_naws` is in neither. |
| S2 | Handler `[{AlchemyNaws.Handler, notify: self()}]`. Case A: receive `IAC DO 31`, then send `IAC SB 31 <<0, 80, 0, 24>> IAC SE` while `:him` is still `:wantyes` and `refute_receive {:session_frame, _, {:naws, _}}`. Then send `IAC WILL 31`, assert silence for 200 ms, a second and third `WILL` still silent, notify `{:alchemy_naws, :negotiated, {:will, 31}, {:yes, :empty}}`, and `Connection.info(conn).options[31].remote == :yes`. Case B, fresh connection: after `DO 31`, send `IAC WONT 31`, assert silence, notify `{:no, :empty}`, `options[31].remote == :no`, and two further `WONT`s silent. Then send `IAC SB 31 <<0, 80, 0, 24>> IAC SE` and `refute_receive {:session_frame, _, {:naws, _}}`. Then send `IAC WILL 31` and receive exactly one `IAC DO 31`, with remote `:yes` again. Case C: enable, send an 80×24 SB and receive that frame, then send `IAC WONT 31` and receive exactly one `IAC DONT 31` (`<<255, 254, 31>>`), with remote `:no` and notify `{:no, :empty}`. Then send `IAC SB 31 <<0, 80, 0, 24>> IAC SE` and `refute_receive {:session_frame, _, {:naws, _}}`. Case D: after `DO 31`, send `IAC DO 31` and receive exactly one `IAC WONT 31`; `options[31].local == :no`; a second `DO 31` gets another single `WONT`. |
| S3 | Enable with `WILL 31`. Send `IAC SB 31 <<0, 80, 0, 24>> IAC SE` and assert `{:session_frame, conn, {:naws, %{width: 80, height: 24}}}`. On a second connection, send `<<1, 44, 0, 200>>` (300×200) and assert `%{width: 300, height: 200}`. |
| S4 | Enable, then one SB per row. Wire data is the four dimension bytes with each `0xFF` written as `IAC IAC`. Assert the session frame. (1) width high: data `FF 00 00 01` → `%{width: 65280, height: 1}`. (2) width low: `00 FF 00 01` → `%{width: 255, height: 1}`. (3) height high: `00 01 FF 00` → `%{width: 1, height: 65280}`. (4) height low: `00 01 00 FF` → `%{width: 1, height: 255}`. (5) combined, the double-unescape trap: data `FF FF 00 FF` → `%{width: 65535, height: 255}`. Also call `decode/2` directly, after `init/1` and `negotiate({:will, 31}, state)`, with the already-unescaped payload `<<255, 0, 0, 255>>` and assert `{:frames, [{:naws, %{width: 65280, height: 255}}], _}`. |
| S5 | Handlers are the NAWS handler, then `{AlchemyCore.TestProtocol.Line, notify: self()}`. Enable. Then send, each as its own write: empty SB (`IAC SB 31 IAC SE`); a 2-byte body; a 3-byte body; a 5-byte body; wire `IAC IAC IAC IAC` as the body (unescapes to two bytes); and `IAC SB 31 <<0, 80, 0, 24>> IAC NOP` (NOP is 241), which aborts the SB in the parser. Assert no `{:naws, _}` frame and that the connection is still up. Then send a valid 80×24 SB and `"ping\r\n"`. Assert `{:naws, %{width: 80, height: 24}}` and `{:test_line, "ping"}`. |
| S6 | Enable once. Send, in order: 80×24, 100×40 (`<<0, 100, 0, 40>>`), `<<0, 0, 0, 24>>`, `<<0, 80, 0, 0>>`, `<<0, 0, 0, 0>>`. Assert these frames in order: `%{width: 80, height: 24}`, `%{width: 100, height: 40}`, `%{width: :unknown, height: 24}`, `%{width: 80, height: :unknown}`, `%{width: :unknown, height: :unknown}`. No frame contains `0` or a negative integer. |
| S7 | `PluginLoader.load([:alchemy_naws, :alchemy_telnet])` returns two `:protocol_handlers` registrations, keys `:naws` and `:telnet_baseline`, whose `options/0` lists are disjoint. Pipeline handlers, NAWS first: NAWS, `AlchemyTelnet.Handler`, and `AlchemyNaws.TestSibling`, each with `notify: self()`. Receive only `IAC DO 31` at startup. Send `IAC DO 0` → `IAC WILL 0`; `IAC DO 3` → `IAC WILL 3`; `IAC DO 6` → `IAC WILL 6 IAC WONT 6`; `IAC DO 201` → `IAC WILL 201` and `{:sibling, :negotiated, {:do, 201}}`. After those four exchanges, `refute_receive {:alchemy_naws, _, _, _}`. Then confirm `WILL 31` with silence and NAWS notify `{:yes, :empty}`. Send `IAC SB 201 "a" IAC IAC "b" IAC SE` and assert `{:sibling_sb, <<"a", 255, "b">>}` plus no further NAWS notify. Send an 80×24 NAWS SB, assert the `{:naws, _}` frame, and `refute_receive {:sibling, :saw, {:subnegotiation, 31, _}}`. |
| S8 | `async: true`. Handlers: NAWS, Telnet, `AlchemyCore.TestProtocol.Line`, `AlchemyNaws.TestSibling`, each notified. (a) Drain `IAC DO 31` on a split connection and a control connection. Write `IAC DO 0` plus `IAC SB 201 "a" IAC IAC "b" IAC SE` one byte at a time versus one write. Both reply `IAC WILL 0` and both deliver `{:sibling_sb, <<"a", 255, "b">>}`. Then enable NAWS and write an 80×24 SB one byte at a time versus one write; both deliver the same `{:naws, %{width: 80, height: 24}}`. (b) Write `<<"x", 255, 255, "y\r\n">>` and assert `{:test_line, <<"x", 255, "y">>}`. (c) `max_frame_bytes: 1_024`, `oversize_policy: :truncate`. A 4 KiB SB for option 201 yields one 1 024-byte `{:sibling_sb, _}`, and a later line still arrives. A 4 KiB SB for option 31 yields no `{:naws, _}` frame, and a later line still arrives. (d) Send `IAC DO 99` three times and receive `IAC WONT 99` each time. Send `IAC WILL 99` three times and receive `IAC DONT 99` each time. Send `IAC DONT 99` and `IAC WONT 99` and assert silence. No `{:alchemy_naws, _, _, _}` and no `{:alchemy_telnet, _, _, _}` for option 99. |
| S9 | `async: false`. Read `mud_port`, assert it equals `String.to_integer(System.fetch_env!("MUD_PORT"))`, listen and close it to prove it is free. `with_live_peer` uses the override in the S9 decision. Assert `ensure_all_started` returned `{:ok, _}`. Start `AlchemyNaws.TestCapture` inside the peer, then `:gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)`. Receive `<<255, 253, 31>>`, send `<<255, 251, 31>>`, send `<<255, 250, 31, 0, 80, 0, 24, 255, 240>>`. Poll `:peer.call` on `frames/0` for up to one second and assert the frames include `{:naws, %{width: 80, height: 24}}`. |

Finish with `MIX_ENV=test mix compile --warnings-as-errors` passing (this proves A1) and every new test failing. Commit `mix.lock` only if Mix changed it. Do not edit `apps/alchemy_core` or `apps/alchemy_telnet`.

### Task 2. Implement the NAWS manifest and handler
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_naws/lib/alchemy_naws/manifest.ex, apps/alchemy_naws/lib/alchemy_naws/handler.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9

Implement `AlchemyNaws.Manifest` and `AlchemyNaws.Handler` as specified under "Package and interfaces" and the three decisions. Match dimension bytes with `<<width::unsigned-big-integer-size(16), height::unsigned-big-integer-size(16)>>`. Map `0` to `:unknown`. Do not unescape `IAC` in the handler.

Change nothing under `apps/alchemy_core`, `apps/alchemy_telnet`, or `config`. Do not edit Task 1 tests. A failing assertion is a handler bug.

Run `set -a; . ./.env.worktree; set +a; mix test`, `MIX_ENV=test mix compile --warnings-as-errors`, and `mix format --check-formatted`. S1–S9 and the existing T2, T3, and T6 suites must pass.

### Task 3. Document the NAWS plugin
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 2
**Files:** README.md
**Covers:** S1, S2, S3, S6, S9

Add one subsection, `### NAWS (option 31)`, immediately after `### Baseline Telnet options` and before `## Plugins`. Leave every other section as it is.

The subsection covers:

- the `apps/alchemy_naws` app, plugin id `:naws`, registration key `:naws`, and option `[31]` only;
- how to enable it, off by default: add `:alchemy_naws` to `config :alchemy_runtime, :plugins` and `:naws` to `connection: [protocol_handlers: [...]]`. It can sit beside `:telnet_baseline`;
- the startup `IAC DO 31`, acceptance of `WILL 31`, silence on a repeat, `WONT 31` leaving the option off with no size frame, and `DO 31` answered by `WONT 31`;
- the subnegotiation layout (four bytes, network order, `IAC` doubled on the wire by core) and the session frame `{:naws, %{width: width, height: height}}`, including `:unknown` for a zero dimension;
- that a short, long, or aborted body produces no frame and leaves the connection up;
- `notify: pid` and the message `{:alchemy_naws, :negotiated, event, {state, queue}}`;
- that the plugin calls `AlchemyTelnet.QMethod` and does not change core parsing.

Do not touch code or tests.

## Risks

- **README collisions.** ECHO, EOR, and MTTS will add their own subsections beside this one. Task 3 inserts a single headed block between the Telnet baseline section and `## Plugins`, so a merge stays a matter of ordering headings.
- **Escaping the payload twice.** Core already removes `IAC IAC`. A second unescape in the handler turns S4's combined `<<255, 255, 0, 255>>` payload into three bytes and drops a real window. S4 case 5 fails if that happens.
- **Empty `{:frames, [], _}` still consumes.** That is what keeps option 31 away from the sibling. Using it for a line or for option 201 would swallow S5's line and S7's sibling SB. The decode table is the contract.
- **`DO 31` on every connect.** The offer is unconditional, including for TCP clients that never negotiate. The bytes are three, the offer timer is the existing `negotiation_timeout_ms`, and `{:timeout, 31}` only clears Q-method state. A deployment that wants NAWS registered but silent would need a later `:offer` opt this task does not add.
- **Assumption A1 fails.** If core or telnet test-support modules are missing from the NAWS code path, Task 1 copies the small driver it needs into `apps/alchemy_naws/test/support` rather than editing the other apps.
- **Port contention (A2).** S9 binds `MUD_PORT`, as do core's listener boot and the Telnet live boot. The precheck makes a collision fail immediately. The test must keep reading the port from the environment.

## Unresolved

None. The window is a session frame, the plugin stays off the default list, and core and the Telnet app stay unchanged.
