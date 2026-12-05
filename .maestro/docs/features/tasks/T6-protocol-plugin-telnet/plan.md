# Plan: Protocol plugin: Telnet
**Status:** Draft
**Task:** T6 Protocol plugin: Telnet (#6)
**PRD:** GitHub issue #6@b3598fa

## Global constraints

Source of truth: issue #6, the user's scope decision, and `qa-plan.md` @ `b1a3b27` (AC1–AC9, S1–S9). Every scenario is automated, and none is user-facing. No UX document, seed data, sign-off accounts, flags or `.maestro/signoff/*.local.json` are needed.

**Scope.** Add a new umbrella app, `apps/alchemy_telnet`. It is a T2 plugin that registers one `:protocol_handlers` handler owning the baseline options BINARY (0, RFC 856), SGA (3, RFC 858) and TIMING-MARK (6, RFC 860). It also exports a reusable RFC 1143 Q-method helper that sibling option plugins (#5: GMCP, MCCP, …) can call.

Out of scope:
- any change to `apps/alchemy_core/lib/**`. `AlchemyCore.Telnet.Parser`, `AlchemyCore.Telnet.Encoder`, `AlchemyCore.Connection` and `AlchemyCore.Connection.Negotiation` are the frozen T3 contract;
- any BINARY framing change in core (see Risks);
- turning the plugin on by default in `config/config.exs` or in the `alchemy` release.

### Verified project facts

Checked on this worktree at `b1a3b27`. These describe the current code; they are not proposals.

- `Alchemy.Protocol.Handler` (`apps/alchemy_core/lib/alchemy/protocol/handler.ex`) has these callbacks: `options/0`, `init/1`, `negotiate/2` (events `{:will|:wont|:do|:dont|:timeout, byte}`), `decode/2`, `encode/2`, and the optional `output_transform/1`.
- `AlchemyCore.Connection.Negotiation.inbound/3`:
  - refuses unowned positive verbs with `WONT`/`DONT` and ignores unowned negative verbs;
  - for an owned option already `:yes` on that side, returns `[]` **without calling the handler**;
  - for an owned `:no` option, marks it `:requested`, calls `negotiate/2`, and refuses the option if the handler did not accept it;
  - for an owned `:yes` option that receives a negative verb, sets `:no`, sends the negative reply itself, and then calls the handler.
- In `Negotiation.emit_one/2`, a positive verb on a `:yes` or `:wantyes` side is suppressed. A positive verb on a `:requested` side sets `:yes` and sends. A positive verb on a `:no` side sets `:wantyes` and arms a timer. A negative verb on a non-`:no` side sets `:no` (there is no `WANTNO` state) and sends. A negative verb on a `:no` side is suppressed.
- `Connection.run_events/2` handles parser events strictly in order: option events go to `Negotiation.inbound/3`, and line, subnegotiation and command events go to `decode/2`. As a result, every reply is enqueued after the output and session frames of the events before it.
- `decode/2` is called on **every** handler, in configured order, for every line, subnegotiation and command event until one returns `{:frames, ...}`. A handler that owns no subnegotiation still sees siblings' SB events.
- `Connection.info/1` returns `options: %{opt => %{local: state, remote: state}}`.
- `PluginLoader.load(apps)` loads each app with `Application.load/1`, reads its `:plugin_manifest` env key and returns `{:ok, %{ids, registrations, children}}`. `PluginSupervisor` passes it `Application.get_env(:alchemy_runtime, :plugins, [])`. That list is `[]` in committed config, and `apps/alchemy_runtime/test/plugin_list_test.exs` asserts it.
- In `:test`, `config/runtime.exs` sets the listener to `port: 0`, and `:alchemy_core, :mud_port` to `MUD_PORT`. `MUD_PORT` and `DB_PORT` are required, have no default, and come from `.env.worktree`.
- `apps/alchemy_core/test/support/*` (`AlchemyCore.TestTransport`, `AlchemyCore.TestPipeline`, `AlchemyCore.TestProtocol.*`, `AlchemyCore.TestPluginStartup`) is compiled only for `MIX_ENV=test`.
- `TestPluginStartup.with_peer/4` maps plugin names through `TestFixtures.app/1` and then overwrites `:alchemy_runtime, :plugins`. It therefore cannot boot a real plugin application such as `:alchemy_telnet`.
- `AlchemyCore.DependencyGraphTest` forbids only `:alchemy_web`, `:alchemy_runtime`, `:phoenix` and the `alchemy_protocol_*` prefix. It does **not** catch a core dependency on `:alchemy_telnet`, so S1 adds that check on the plugin side.
- `apps/alchemy_fixture_plugin` is the reference plugin app. It has `{:alchemy_core, in_umbrella: true}`, `env: [plugin_manifest: ...]`, and a test helper that calls `Alchemy.TestSupport.setup_database!/1` through `apply/3`.
- `README.md` documents plugins and protocol handlers ("Telnet socket server" and plugin sections), so this task gets a docs task.

### Assumptions to verify (Task 1)

- **A1.** An `in_umbrella` dependency is compiled in the parent's `MIX_ENV`, so the `alchemy_core` `test/support` modules are on the code path when `apps/alchemy_telnet` tests run. Mix documents this ("sharing the same environment"). Task 1 proves it with `MIX_ENV=test mix compile --warnings-as-errors` and a test that references `AlchemyCore.TestPipeline`.
- **A2.** Umbrella `mix test` runs one app at a time, so S8 (`alchemy_telnet`) and T3's S2 (`alchemy_core`) never bind `MUD_PORT` at the same time. S8 still prechecks that the port is free and fails with a clear message if it is not.

### Decision: TIMING-MARK is answered with `WILL 6` then `WONT 6` (controller-confirmed, option A)

Core's `Negotiation` never calls the handler for a positive verb on a `:yes` side. If the plugin left core's local state for 6 at `:yes`, the second independent `DO 6` would be swallowed and AC4 would fail. The handler therefore answers every `DO 6` with `[{:will, 6}, {:wont, 6}]`, which puts `IAC WILL 6 IAC WONT 6` on the wire:
- Core moves `:requested` → `:yes` → `:no` within that one call.
- The peer's eventual `DONT 6` reaches a `:no` side and is ignored, so negotiation stays bounded and cannot loop.
- The next `DO 6` draws a fresh `WILL 6`, and core's state for 6 always ends `:no` ("never left on").

TIMING-MARK does **not** use the Q-method helper's persistent states. `WILL 6` from the peer is refused with `DONT 6`, because the server never asks for timing marks.

Rejected: a core change that teaches `Negotiation` about point-in-time options, such as an optional `point_in_time_options/0` callback. It gives a cleaner wire (`WILL 6` alone), but it changes the frozen T3 contract the user ruled out.

Rejected: modelling 6 like BINARY/SGA. Core suppresses the second `DO 6`, which is the exact bug the QA risk section calls out.

**QA plan follow-up.** S4's wording in `qa-plan.md` says "draws a `WILL 6` reply". It needs a matching tweak: the reply is `IAC WILL 6 IAC WONT 6`, and core's local state for 6 ends `:no`. The tests written here assert that. The QA owner should amend `qa-plan.md`; this plan does not edit it.

### Decision: the S8 live boot uses a `:peer`, and the default config is unchanged

S8 boots a fresh `:peer` with these settings:
- `:alchemy_runtime, :plugins` set to `[:alchemy_telnet]`;
- `AlchemyCore.TcpListener` deep-merged with `port: mud_port` and `connection: [protocol_handlers: [:telnet_baseline]]`.

Here `mud_port` is `Application.fetch_env!(:alchemy_core, :mud_port)`, and the test asserts it equals `String.to_integer(System.fetch_env!("MUD_PORT"))`. A plain `:gen_tcp` client then connects from the parent to `127.0.0.1:mud_port` and sends `IAC DO 3`. It asserts `IAC WILL 3` comes back, followed by `IAC DO 0` → `IAC WILL 0`. This is the T3 S2 pattern.

The helper is the plugin's own `AlchemyTelnet.TestPeer.with_live_peer/2`, in `apps/alchemy_telnet/test/support/test_peer.ex` and modelled on `TestPluginStartup.with_peer/4`. It does the following:
1. starts a `:peer` with the parent's code paths;
2. copies the env of `:alchemy_core`, `:alchemy_runtime`, `:logger`, `:ecto`, `:ecto_sql`, `:postgrex` and `:db_connection`;
3. deep-merges the overrides;
4. sets `:plugins` last;
5. runs `ensure_all_started(:alchemy_core)`;
6. always calls `:peer.stop/1`.

Rejected: adding the plugin to the committed `config.exs` and `:alchemy_runtime, :plugins`. In `:test` the listener binds port 0 anyway, so S8 would still need a peer. It would also break `plugin_list_test.exs`, and it would turn on a protocol plugin by default, which is a product decision outside this task.

Rejected: changing core's `TestPluginStartup.with_peer/4` to accept real app atoms. It is shared T2/T3 test support, and a local helper keeps this task's change set inside the new app.

### Package and interfaces

**App.** `apps/alchemy_telnet/mix.exs` is a copy of the fixture plugin's `mix.exs` with these differences:
- `app: :alchemy_telnet`;
- `elixirc_paths(:test) == ["lib", "test/support"]`;
- `env: [plugin_manifest: AlchemyTelnet.Manifest]`;
- deps are only `{:alchemy_core, in_umbrella: true}`.

It has no `mod:` and starts no processes. The root `mix.exs` and the releases are unchanged.

**Manifest.** `AlchemyTelnet.Manifest` (`@behaviour Alchemy.Plugin`), `manifest/0`:

```elixir
%Alchemy.Plugin.Manifest{
  id: :telnet,
  version: "0.1.0",
  contract_version: Alchemy.Plugin.contract_version(),
  registrations: [
    %Alchemy.Plugin.Registration{type: :protocol_handlers, key: :telnet_baseline,
      owner: :telnet, module: AlchemyTelnet.Handler,
      contract_version: Alchemy.Plugin.contract_version(), metadata: []}
  ]
}
```

Build the registration with the struct's real field names from `apps/alchemy_core/lib/alchemy/plugin/registration.ex`.

**Handler.** `AlchemyTelnet.Handler` (`@behaviour Alchemy.Protocol.Handler`):
- `options/0` returns `[0, 3, 6]`.
- `init(opts)` takes a keyword list (registration metadata or `{AlchemyTelnet.Handler, opts}` in `:handlers`):
  - `:offer` is a list of `{:will | :do, 0 | 3}`, default `[]`, sent from `init/1` through `QMethod.request/4`;
  - `:notify` is a pid or `nil`, default `nil`.
  - It returns `{:ok, %{q: QMethod.t(), notify: pid | nil}, outs}`.
  - With the default `offer: []`, it sends nothing, so a connection without explicit offers behaves exactly as under T3.
- `negotiate/2`:

| Event | State | Reply |
|---|---|---|
| `{:do, 0}` | local `:no` | `{:will, 0}`; local → `:yes` |
| `{:do, 0}` | local `:wantyes` (crossed offer) | `[]`; local → `:yes` |
| `{:will, 0}` | remote `:no` | `{:do, 0}`; remote → `:yes` |
| `{:will, 0}` | remote `:wantyes` (crossed offer) | `[]`; remote → `:yes` |
| `{:do, 3}` | local `:no` | `{:will, 3}`; local → `:yes` |
| `{:do, 3}` | local `:wantyes` (crossed offer) | `[]`; local → `:yes` |
| `{:will, 3}` | any | `[]`; core refuses (`DONT 3`) |
| negative verb on 0 or 3 | any | `QMethod.inbound/3` result; core suppresses duplicates |
| `{:timeout, opt}` | any | `QMethod.timeout/3`; side → `:no` |
| `{:do, 6}` | any | `[{:will, 6}, {:wont, 6}]`; no Q-method state kept |
| any other event on 6 | any | `[]` |

  After each call, when `notify` is set, it sends `{:alchemy_telnet, :negotiated, event, QMethod.state(q, side, opt)}`. For option 6 the last element is `nil`. Notifications cover owned options only.
- `decode/2` always returns `{:pass, state}`, with state unchanged and no notify. Options 0, 3 and 6 have no subnegotiation, and passing keeps AC6 true even when this handler is listed first.
- `encode/2` always returns `:pass`.
- `output_transform/1` is not defined.

**Q-method helper.** `AlchemyTelnet.QMethod` is a pure module with no process, no transport, and nothing specific to options 0, 3 or 6:

```elixir
@type state :: :no | :yes | :wantno | :wantyes
@type queue :: :empty | :opposite
@type side  :: :us | :him            # us = WILL/WONT side, him = DO/DONT side
@type out   :: {:will | :wont | :do | :dont, 0..255}
@opaque t

new() :: t
state(t, side, opt) :: {state, queue}                  # default {:no, :empty}
request(t, side, opt, :enable | :disable) :: {t, [out]}   # our own ask
inbound(t, {:will | :wont | :do | :dont, opt}, accept? :: boolean | (opt -> boolean)) :: {t, [out]}
timeout(t, side, opt) :: {t, [out]}                    # WANTYES/WANTNO with no answer -> :no, :empty, []
```

`request/4` and `inbound/3` implement the RFC 1143 §7 tables exactly. That includes the queue bit: the AC7 "REQUEST qualifier" is RFC 1143's `OPPOSITE` queue, set when a request arrives while a `WANT*` is outstanding. For example, `request(:disable)` in `:wantyes`/`:empty` gives `:wantyes`/`:opposite` with no output. `inbound/3`:
- returns `[]` for any verb that confirms the current state;
- treats a positive verb that crosses our own outstanding positive offer as its answer (`:wantyes` → `:yes`, no reply);
- never emits two outputs for one event.

`timeout/3` exists because core's S14 timer produces `{:timeout, opt}`, a case RFC 1143 does not cover. The helper keys state by `{side, opt}`, so one `t` can hold several options.

### Invariants

- `apps/alchemy_core/**` and `config/**` are untouched, apart from what Mix writes to `mix.lock`. No new hex dependencies are added.
- `alchemy_core`'s compiled `.app` graph and Mix deps tree never reach `:alchemy_telnet` (S1 asserts this).
- The handler never answers, consumes or mutates events for options other than 0, 3 and 6.
- Core's local state for option 6 is always `:no` after every handler call.
- Every T29, T2 and T3 test stays green.
- No hard-coded port anywhere. S8 reads `MUD_PORT`; everything else binds 0.
- `AlchemyTelnet.QMethod` has no reference to options 0, 3 or 6, to `AlchemyTelnet.Handler`, or to `AlchemyCore.*`.

### Commands and setup

From the umbrella root:
1. `bin/setup`.
2. `set -a; . ./.env.worktree; set +a; mix test`.
3. `MIX_ENV=test mix compile --warnings-as-errors`.
4. `mix format --check-formatted`.

A Postgres instance on `DB_PORT` is needed only because booting `:alchemy_core` starts `Alchemy.Repo`. The plugin has no migrations, so `test_helper.exs` calls `setup_database!([])` through `apply/3`, as the fixture plugin does.

## Waves

The plan runs in four waves. Each wave integrates the one before it, so they are sequential:
1. Task 1 scaffolds the app and writes every failing scenario test.
2. Task 2 builds the pure Q-method helper.
3. Task 3 builds the handler and manifest on top of the helper.
4. Task 4 documents the plugin.

### Task 1. Scaffold `apps/alchemy_telnet` and write failing tests for S1–S9
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_telnet/mix.exs, apps/alchemy_telnet/.formatter.exs, apps/alchemy_telnet/test/test_helper.exs, apps/alchemy_telnet/test/support/test_peer.ex, apps/alchemy_telnet/test/support/fixtures.ex, apps/alchemy_telnet/test/telnet_registration_test.exs, apps/alchemy_telnet/test/telnet_binary_option_test.exs, apps/alchemy_telnet/test/telnet_sga_option_test.exs, apps/alchemy_telnet/test/telnet_timing_mark_test.exs, apps/alchemy_telnet/test/telnet_q_method_simultaneous_offer_test.exs, apps/alchemy_telnet/test/telnet_sibling_coexistence_test.exs, apps/alchemy_telnet/test/telnet_q_method_helper_test.exs, apps/alchemy_telnet/test/telnet_live_boot_test.exs, apps/alchemy_telnet/test/telnet_core_regression_test.exs, mix.lock
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9

Create the app skeleton described under "Package and interfaces": `mix.exs`, `.formatter.exs`, and `test_helper.exs` mirroring `apps/alchemy_fixture_plugin`. Add **no** `lib/` modules. Tests and support reach `AlchemyTelnet.Manifest`, `AlchemyTelnet.Handler` and `AlchemyTelnet.QMethod` through module attributes and `apply/3`, so that `MIX_ENV=test mix compile --warnings-as-errors` passes while every new test fails at runtime. This is the T3 Task 1 pattern.

`test/support/fixtures.ex` contains:
- `AlchemyTelnet.TestSibling` (`Alchemy.Protocol.Handler`). It owns option 201 and accepts `DO 201` with `WILL 201`. It sends `{:sibling, :negotiated, event}` and `{:sibling, :decoded, event}` to `opts[:notify]`. `decode({:subnegotiation, 201, bin}, s)` returns `{:frames, [{:sibling_sb, bin}], s}`.
- `AlchemyTelnet.TestQMethodOption` (`Alchemy.Protocol.Handler`). It owns option 202 and is implemented **only** through `apply(AlchemyTelnet.QMethod, ...)`: `init` calls `new/0`, and `negotiate` calls `inbound/3` with `accept?: true` or `timeout/3`. It is the sibling-style caller for AC7.

`test/support/test_peer.ex` holds `AlchemyTelnet.TestPeer.with_live_peer(overrides, callback)`, as specified in the S8 decision.

Per-scenario assertions. Use `AlchemyCore.TestPipeline` `:test_transport` unless stated otherwise. Pass handlers through `handlers:`, with `session: {AlchemyCore.TestSession, notify: self()}`.

| Id | Assertions |
|---|---|
| S1 | `AlchemyTelnet.Manifest.manifest()` has `id: :telnet`, `version`, and `contract_version == Alchemy.Plugin.contract_version()`. `AlchemyCore.PluginLoader.load([:alchemy_telnet])` returns `{:ok, snap}` with exactly one `:protocol_handlers` registration, `key: :telnet_baseline`, `owner: :telnet`, `module: AlchemyTelnet.Handler`, and `module.options() == [0, 3, 6]`. Read `Application.app_dir(:alchemy_core, "ebin/alchemy_core.app")` and walk its transitive `:applications` closure, as `dependency_graph_test.exs` does. Assert that `:alchemy_telnet` is absent from that closure. |
| S2 | Handlers `[{AlchemyTelnet.Handler, notify: self()}]`. Case A: send `IAC DO 0`, and receive exactly `IAC WILL 0`. Case B, a fresh connection: send `IAC WILL 0`, and receive exactly `IAC DO 0`. In each case, resend the same verb twice more and assert no bytes within 200 ms. Assert `Connection.info(conn).options[0]` is `:yes` on the side used, and that the notify state is `{:yes, :empty}`. |
| S3 | Send `IAC DO 3`, and receive exactly `IAC WILL 3`. Resend, and assert silence for 200 ms and `options[3].local == :yes`. |
| S4 | Use `TestEchoSession` and handler `[AlchemyTelnet.Handler, AlchemyCore.TestProtocol.Line]`, with Line second so it encodes the echo. Send one chunk, `"one\r\n" <> IAC DO 6 <> "two\r\n"`, and assert the received byte stream is exactly `"<<one>>\r\n" <> IAC WILL 6 <> IAC WONT 6 <> "<<two>>\r\n"`. Assert `options[6].local == :no`. Then send `IAC DONT 6` and assert silence. Later, send an independent `IAC DO 6` and assert a fresh `IAC WILL 6 IAC WONT 6`. |
| S5 | Handlers `[{AlchemyTelnet.Handler, offer: [{:will, 0}], notify: self()}]`. Receive the offer `IAC WILL 0` before sending anything. Then send `IAC DO 0`, which crosses it, and then a duplicate `IAC DO 0`. Assert the server sends no further bytes within 300 ms, so the server's total is ≤ 2 negotiation verbs (1 here). Assert `options[0].local == :yes` and the notify state `{:yes, :empty}`. Repeat for the remote direction with `offer: [{:do, 0}]` and the client's `IAC WILL 0`. |
| S6 | Handlers `[{AlchemyTelnet.Handler, notify: self()}, {AlchemyTelnet.TestSibling, notify: self()}]`, with Telnet **first**. Send `IAC DO 201`, and assert the reply `IAC WILL 201` and `{:sibling, :negotiated, {:do, 201}}`. Send `IAC SB 201 "a" IAC IAC "b" IAC SE`, and assert `{:session_frame, _, {:sibling_sb, <<"a", 255, "b">>}}`. Assert `refute_received {:alchemy_telnet, _, _, _}` and that `options` contains no key 0, 3 or 6. |
| S7 | Pure unit tests on `AlchemyTelnet.QMethod`, with no connection. Run the full RFC 1143 table for both sides on option 202: clean enable (`request :enable` → `WANTYES` + `{:will, 202}`, then inbound `DO` → `YES`, `[]`); clean refuse (`WANTYES` + `DONT` → `NO`, `[]`); peer enable accepted and refused (`accept?` true/false → `{:will}`/`{:wont}`); peer disable from `YES` (→ `NO` + `WONT`); our disable (`YES` → `WANTNO` + `WONT`, then `DONT` → `NO`); the crossed offer (`WANTYES` + `DO` → `YES`, `[]`); both queue transitions (`WANTYES`/`:empty` + `request :disable` → `:opposite`, then `DO` → `WANTNO` + `WONT`; and the mirror for `WANTNO`); duplicates ignored in `YES` and `NO`; and `timeout/3` → `{:no, :empty}`. Then drive `AlchemyTelnet.TestQMethodOption` through a connection: `DO 202` → `WILL 202`, the repeat is silent, and `DONT 202` → `WONT 202`. |
| S8 | `async: false`. Read `mud_port`, assert it equals the env value, then bind and release it to precheck that it is free. Call `with_live_peer([{:alchemy_core, AlchemyCore.TcpListener, [port: mud_port, connection: [protocol_handlers: [:telnet_baseline]]]}], cb)`. Assert `ensure_all_started` returned `{:ok, _}`. From the parent, `:gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)`, send `IAC DO 3` and receive `IAC WILL 3`, then send `IAC DO 0` and receive `IAC WILL 0`. |
| S9 | Handlers `[{AlchemyTelnet.Handler, notify: self()}, {AlchemyCore.TestProtocol.Line, notify: self()}, {AlchemyTelnet.TestSibling, notify: self()}]` in every case. (a) Split: write `IAC`, `DO`, `0`, then `IAC SB 201`, … one byte per `TestTransport.write`, and assert replies identical to the unsplit control. (b) Write `"x" 255 255 "y\r\n"`, and assert the frame `{:test_line, <<"x", 255, "y">>}`. (c) Use `max_frame_bytes: 1_024`, `oversize_policy: :truncate`, and a 4 KiB SB body for option 201. Assert one frame with a 1 024-byte payload and that a later line still round-trips. (d) Send `IAC DO 99`, receive `IAC WONT 99`, resend, and assert silence. Send `IAC WILL 99`, receive `IAC DONT 99`, resend, and assert silence. Assert no `{:alchemy_telnet, …}` message for (a)'s option 201 or for 99. |

Finish with `MIX_ENV=test mix compile --warnings-as-errors` passing (this proves A1) and every new test failing. Commit `mix.lock` only if Mix changed it.

### Task 2. Implement the RFC 1143 Q-method helper
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_telnet/lib/alchemy_telnet/q_method.ex
**Covers:** S7

Implement `AlchemyTelnet.QMethod` exactly as specified under "Package and interfaces", following the RFC 1143 §7 tables. Write a `@moduledoc` that explains how to use it from a sibling handler under core:
- core already drops duplicate verbs and settles self-initiated disables immediately, because it has no `WANTNO`;
- a sibling that disables on its own should therefore call `timeout/3` or `inbound/3` with the expected `DONT`/`WONT` when it needs its view to read `:no`.

`telnet_q_method_helper_test.exs` must be fully green, including its connection case (it uses only `TestQMethodOption`). Do not edit Task 1 tests.

### Task 3. Implement the Telnet handler and manifest
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2
**Files:** apps/alchemy_telnet/lib/alchemy_telnet/handler.ex, apps/alchemy_telnet/lib/alchemy_telnet/manifest.ex
**Covers:** S1, S2, S3, S4, S5, S6, S8, S9

Implement `AlchemyTelnet.Manifest` and `AlchemyTelnet.Handler` per "Package and interfaces":
- BINARY and SGA go through `QMethod`;
- TIMING-MARK answers every `DO 6` with `[{:will, 6}, {:wont, 6}]` and keeps no state;
- `decode/2` and `encode/2` always pass;
- notifications go out only for owned options.

Change nothing under `apps/alchemy_core` or `config`. Run `set -a; . ./.env.worktree; set +a; mix test`, `MIX_ENV=test mix compile --warnings-as-errors` and `mix format --check-formatted`. All of S1–S9 and every existing T29, T2 and T3 test must pass. Do not edit Task 1 tests. A failing S4 or S5 is a handler bug, not a reason to loosen the test.

### Task 4. Document the Telnet plugin
**Role:** tech-writer
**Tier:** pool
**Wave:** 4
**Depends on:** 2, 3
**Files:** README.md
**Covers:** S1, S4, S7, S8

Add a "Telnet baseline options plugin" section to `README.md`. It should cover:
- the `apps/alchemy_telnet` app, plugin ID `:telnet`, and registration key `:telnet_baseline`;
- how to enable it: add `:alchemy_telnet` to `config :alchemy_runtime, :plugins` and `:telnet_baseline` to `connection: [protocol_handlers: [...]]`. It is off by default;
- the owned options 0, 3 and 6, with the exact replies, including TIMING-MARK's `WILL 6` followed by `WONT 6` and why (point-in-time; core settles state);
- the `offer:` and `notify:` opts;
- that BINARY does not change core line framing;
- a short `AlchemyTelnet.QMethod` example for a sibling option handler, with the core-interaction note from Task 2.

Do not touch code or tests.

## Risks

- **BINARY framing.** RFC 856 relaxes NVT conventions once BINARY is agreed. Core's frozen parser keeps `CR LF`/`CR NUL` framing and has no BINARY mode. This task only agrees to BINARY; framing that actually changes needs a future core API change and a new scenario.
- **TIMING-MARK wire shape.** `IAC WILL 6 IAC WONT 6` is unusual. A strict client may answer `DONT 6`, which core ignores, so the exchange stays bounded. If a real client misbehaves, revisit the rejected core option.
- **Helper/core drift.** Core has no `WANTNO`, and it swallows confirmations before the handler sees them. A sibling's helper view can therefore read `:wantno` while core reads `:no`. The plugin's own handler never self-disables BINARY/SGA, so it is unaffected. The documentation (Task 2 moduledoc, Task 4) tells siblings how to resync. Add a real-caller scenario when the first #5 plugin lands.
- **Assumption A1 fails.** If the core `test/support` modules are not on the path, Task 1 must copy the needed driver code into `apps/alchemy_telnet/test/support` rather than change core.
- **Port contention (A2).** S8 binds `MUD_PORT` and so do core's S2 and the release smoke test. Its precheck makes contention fail loudly rather than flake.

## Unresolved

- Whether the `alchemy` release should include `:alchemy_telnet` (as `:load`) and whether it should be enabled by default are product decisions. Both are deliberately left out here.
- `qa-plan.md` S4 needs the wording tweak described in the TIMING-MARK decision. It is owned by QA.
