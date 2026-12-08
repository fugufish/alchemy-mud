# Plan: Protocol plugin: MSSP
**Status:** Approved
**Task:** T13 Protocol plugin: MSSP (#13)
**PRD:** GitHub issue #13@2b97cc4171c47280cd63793d89973a282deb9ab8

## Global constraints

Source of truth: issue #13 (epic #5), the user's two decisions after plan review (reviewer run `20261207T231055-reviewer-741ae0`), and the revised `qa-plan.md` @ `60a539a86776bb992d5223f1542d10e01f6acb74` (AC1–AC12, S1–S12). Every scenario is automated, and none is user-facing. There is no PRD, architecture or UX document (task path). No seed data, sign-off accounts, flags or `.maestro/signoff/*.local.json` are needed.

**Scope.** Add a new umbrella app, `apps/alchemy_mssp`. It is a T2 plugin that registers one `:protocol_handlers` handler owning MSSP (option 70).
- The handler offers `WILL 70` on connect.
- A `DO 70` that turns the option on gets exactly one `IAC SB 70 … IAC SE`. It carries `NAME`, `PLAYERS`, `UPTIME` and any configured optional variables, all computed at send time.
- MSSP then stays on. A repeat `DO 70` while the option is on is suppressed by core. A `DONT 70` followed by `DO 70` turns the option on again and draws a fresh `SB`.

**User decisions (2026-12-07).**
1. **Negotiation.** Option 70 follows normal RFC 1143 (Q-method) behaviour, carried out by core. The earlier `WILL`/`SB`/`WONT`-per-`DO` design is withdrawn.
2. **PLAYERS.** It comes from a swappable `AlchemyMssp.Status` source whose default is the open-connection count. The user approved this default as a documented stand-in until logins exist. Tests use a stub source.

**Shared files: none are touched.** This is deliberate, because the sibling #5 plugins (NAWS, EOR, ECHO, CHARSET, MTTS, GMCP) are being built in parallel in their own `apps/alchemy_<name>`:
- `config/*.exs` is unchanged. The plugin is off by default, and its settings have code defaults.
- The root `mix.exs` is unchanged. `apps_path: "apps"` finds the new app on its own, and the releases are not edited.
- `apps/alchemy_core/**` is unchanged, both `lib` and `test`. Core's `Negotiation` already provides the required Q-method behaviour.
- `apps/alchemy_telnet/**` is unchanged. It is used only as a test-only dependency, through its public `AlchemyTelnet.Handler`.
- The root `README.md` is unchanged. Plugin docs live in `apps/alchemy_mssp/README.md` (see Unresolved).
- `mix.lock` changes only if Mix rewrites it. `in_umbrella` deps do not appear in it, and no hex dependency is added.

If any task finds it must edit one of these files, it stops and reports. It does not make the edit.

Out of scope:
- any change to core negotiation;
- a core player, session or uptime subsystem. Only a small, injectable source inside the plugin is added;
- turning the plugin on by default in `config/config.exs`, `:alchemy_runtime, :plugins` or the `alchemy` release;
- MSSP-over-GMCP, and the plaintext `MSSP-REQUEST` crawler form.

### Verified project facts

Checked on this worktree at `60a539a`. These describe the current code; they are not proposals.

- `Alchemy.Protocol.Handler` (`apps/alchemy_core/lib/alchemy/protocol/handler.ex`) has the callbacks `options/0`, `init/1`, `negotiate/2`, `decode/2` and `encode/2`, plus the optional `output_transform/1`. A `negotiation_out` is `{:will | :wont | :do | :dont, byte}` or `{:subnegotiation, byte, iodata}`.
- `Negotiation.emit_one/2` sends `{:subnegotiation, opt, payload}` through `Encoder.command(:subnegotiation, …)`. That function doubles every `0xFF` in the payload (`encoder.ex:68-72`) and does nothing to bytes 0, 1 or 2.
- **Core already implements the Q-method for owned options (`negotiation.ex`).** Applied to option 70:
  - `init/1` emitting `{:will, 70}` on a `:no` local side sets it to `:wantyes`, sends `IAC WILL 70` and arms the negotiation timer.
  - An inbound `DO 70` on `:wantyes` cancels the timer, sets `:yes` and calls the handler. In the handler's output, a `{:will, 70}` is then suppressed (the side is already `:yes`) and an `{:subnegotiation, 70, _}` is sent.
  - An inbound `DO 70` on `:yes` returns `[]` **without calling the handler**. This is the RFC 1143 suppression the user chose.
  - An inbound `DONT 70` on `:yes` sets `:no`, **sends `IAC WONT 70` itself**, and then calls the handler. On `:wantyes` it sets `:no` and calls the handler without sending anything. On `:no` it is ignored.
  - An inbound `DO 70` on `:no` sets `:requested` and calls the handler. If the handler returns `{:will, 70}`, core sets `:yes` and sends it; otherwise core refuses with `WONT 70`.
  - A timer that fires on `:wantyes` sets `:no` and calls the handler with `{:timeout, 70}`.
  - An inbound `WILL 70` (the client offering to do MSSP) goes to the remote side. Unless the handler returns `{:do, 70}`, core refuses it with `DONT 70`.
- `Connection` offers every line, subnegotiation and command event to every handler's `decode/2` in turn. A subnegotiation that every handler passes is dropped (`connection.ex:325`). An unowned positive verb is refused by core.
- `TcpListener` starts each configured protocol handler as `{registration.module, registration.metadata}` (`tcp_listener.ex:54-67`). So `init/1` receives `[]` in a live boot. Tests pass `{module, opts}` through `:handlers`.
- **Plugins are loaded, not started.** `PluginLoader.load/1` calls only `Application.load/1`; it never calls `ensure_all_started` (`plugin_loader.ex:149-172`). An application `mod:` callback in the plugin would therefore never run. What does run is each manifest `children` entry: `PluginSupervisor` starts one `PluginWorkerSupervisor` per plugin that declares children, and each worker is `:permanent` (`plugin_supervisor.ex:45-50`, `plugin_worker_supervisor.ex`). Both are restarted whenever `AlchemyCore.Supervisor` restarts `PluginSupervisor`.
- **No core source for player count or uptime exists.** Nothing in `apps/alchemy_core/lib` or `apps/alchemy_runtime/lib` counts players or sessions or records a start time. Every connection is a `:temporary` child of the named `AlchemyCore.ConnectionSupervisor` (`connection.ex:11,43`), and `DynamicSupervisor.count_children/1` is standard OTP.
- `apps/alchemy_telnet` (T6) is the template:
  - `mix.exs` has `elixirc_paths(:test) == ["lib", "test/support"]` and `env: [plugin_manifest: …]`.
  - `test_helper.exs` calls `Alchemy.TestSupport.setup_database!([])` through `apply/3`.
  - `AlchemyTelnet.TestPeer.with_live_peer/2` hard-codes `:alchemy_runtime, :plugins` to `[:alchemy_telnet]`.
  - `AlchemyTelnet.Handler` owns `[0, 3, 6]`, answers `DO 3` with `WILL 3`, and notifies `{:alchemy_telnet, :negotiated, event, q_state}` for owned options only.
  - `telnet_core_regression_test.exs` is the S10 template.
- In `:test`, `config/runtime.exs` binds the listener to port 0 and sets `:alchemy_core, :mud_port` from the required `MUD_PORT` (`.env.worktree`). Nothing has a default port.
- `AlchemyCore.TestPipeline`, `AlchemyCore.TestProtocol.Line` (`{:test_line, bin}` frames) and `AlchemyCore.TestSession` (`{:session_frame, conn, frame}` to `notify`) are on the test path of in-umbrella dependants. T6 proved this as its assumption A1.

### Assumptions to verify (Task 1)

- **A1.** A test-only umbrella dep, `{:alchemy_telnet, in_umbrella: true, only: :test}`, compiles under `MIX_ENV=test`, and `AlchemyTelnet.Handler` is callable from `apps/alchemy_mssp` tests. Task 1 proves it with `MIX_ENV=test mix compile --warnings-as-errors`. If it fails, S9 and S10 fall back to a local fixture that owns `[0, 3, 6]` and answers `DO 3` with `WILL 3`, as the QA plan allows.
- **A2.** Umbrella `mix test` runs one app at a time, so S12 here and T6's S8 never bind `MUD_PORT` together. S12 still prechecks that the port is free.
- **A3.** A manifest child whose `start_link/1` returns `:ignore` is accepted by `PluginWorkerSupervisor` (`Supervisor.init` with a `:permanent` child). This is standard OTP: the child is recorded as not running and is never restarted. S1 and S12 prove it, because the peer boot must return `{:ok, _}` with the child declared.

### Reuse

- **Core `Negotiation` is the Q-method.** The handler keeps no option state. Core tracks `:no`/`:wantyes`/`:yes`, suppresses a repeat `DO 70`, sends the `WONT 70` that acknowledges a `DONT`, and settles timeouts. The handler only decides what to send when the option turns on.
- **`AlchemyTelnet.Handler`** is the S9/S10 sibling fixture (test-only).
- **`AlchemyTelnet.TestPeer`** is copied into the plugin, not reused (see the S12 decision).

`AlchemyTelnet.QMethod` is not used. Core already holds the authoritative state for 70. A second Q-method copy in the handler could drift from core's copy, as T6's helper/core-drift risk describes, and it would make `alchemy_telnet` a runtime dependency of this plugin.

### Decision: option 70 is an ordinary Q-method option, and one `SB` is sent each time it turns on (user decision 1)

The handler answers every `{:do, 70}` it is called with as follows:

```elixir
[{:will, 70}, {:subnegotiation, 70, payload}]   # payload built now
```

Core only calls the handler for `DO 70` when the option is turning on. Here is how core processes that output in each case:
- **First `DO 70`, answering our `init/1` offer.** The side goes `:wantyes` → `:yes` before the call, so the `WILL` is suppressed and only `SB` goes out. Wire: `IAC SB 70 … IAC SE`. MSSP stays `:yes`.
- **Repeat `DO 70` while `:yes`.** Core returns `[]` without calling the handler. The wire is silent, and no data is served again on this connection.
- **`DONT 70` while `:yes`.** Core sends `IAC WONT 70` and sets `:no`, and the handler returns `[]`.
- **Then `DO 70` again (turning it back on).** The side goes `:no` → `:requested`, so the `WILL` is sent (`:requested` → `:yes`), then a fresh `SB`. Wire: `IAC WILL 70 IAC SB 70 … IAC SE`.
- **`DONT 70` answering the offer, or no answer before the timer.** The side goes `:wantyes` → `:no`, and the handler returns `[]`. Nothing is sent (AC4).

Fresh data therefore comes from a new connection or from turning the option off and on again (AC3, AC5, AC11).

Rejected: answering with `WILL`, `SB`, `WONT` on every `DO` (the TIMING-MARK pattern, this plan's previous draft). The user rejected it. It leaves MSSP reported as off after the data is sent, and it gives a repeat `DO` a meaning RFC 1143 does not.

Rejected: keeping state in the handler through `AlchemyTelnet.QMethod`. It duplicates core's state, as covered under Reuse.

Rejected: a core change to let the handler see repeat `DO`s. It edits the frozen T3 contract in shared `alchemy_core`, and the user decided repeats are no-ops anyway.

### Decision: `PLAYERS`/`UPTIME` come from an injectable `AlchemyMssp.Status` source (user decision 2)

No core source exists (see the facts above), so the plugin defines a small behaviour and adds no core subsystem:

```elixir
defmodule AlchemyMssp.Status do
  @callback players(arg :: term()) :: non_neg_integer()
  @callback uptime(arg :: term()) :: non_neg_integer()   # Unix seconds of server start, per the MSSP spec
end
```

The source is chosen from the first of these that is present:
1. the handler opt `status: {module, arg}`;
2. `Application.get_env(:alchemy_mssp, :status)` (`{module, arg}`);
3. `{AlchemyMssp.Status.Default, []}`.

`AlchemyMssp.Status.Default` works as follows:
- **`players/1`** returns `DynamicSupervisor.count_children(AlchemyCore.ConnectionSupervisor).active`. It catches `:exit` (for example, when the supervisor is not running) and returns `0`.
  - **This is a user-approved stand-in.** Until a login or character system exists, every open connection counts as a player, including crawlers and connections that have not logged in. The behaviour is the seam where a real player source replaces it, with no handler change. The `@moduledoc` and the app README must say this.
- **`uptime/1`** returns `:persistent_term.get({AlchemyMssp, :started_at}, vm_start)`. Here `vm_start` is `:erlang.convert_time_unit(:erlang.system_info(:start_time) + :erlang.time_offset(), :native, :second)`.

The source is called in `negotiate/2` each time an `SB` is built, and never cached in handler state. If a call raises or exits, the handler logs a warning and uses `AlchemyMssp.Status.Default`'s value for that field, so a broken source cannot crash a connection (AC11).

Tests inject `AlchemyMssp.TestStatus`, a stub source whose `arg` is an `Agent` pid holding `%{players: n, uptime: t}`. This keeps the connection scenarios async-safe and lets tests change values between two `SB`s.

Rejected: a module-only source (no `arg`) backed by global state. Async tests would race on it.

Rejected: adding `players/0` or `started_at/0` to `alchemy_core`. That creates a new core subsystem in a shared app.

### Decision: `UPTIME` is the plugin's own recorded start time, falling back to VM start (reviewer point)

The reviewer noted that the VM start time goes stale if the server restarts inside the same VM. Recording a start time is simple, but **not** in an application `mod:` callback, because plugin apps are only loaded, never started (see the facts above).

Instead, the manifest declares one child, `AlchemyMssp.StartTime`:
- Its `start_link/1` runs `:persistent_term.put({AlchemyMssp, :started_at}, System.os_time(:second))` and returns `:ignore`, so no process stays alive.
- `PluginSupervisor` starts it on every core boot, including every time `AlchemyCore.Supervisor` restarts `PluginSupervisor`. So the timestamp tracks the server's start, not the VM's.
- One `:persistent_term` write per boot is negligible.

`Status.Default.uptime/1` falls back to the VM start time only when the key is absent. That happens in tests that drive the handler over `:test_transport` without booting the plugin.

Known limitation: the timestamp moves forward on a restart of `PluginSupervisor` alone, not just on a full server restart. For MSSP's "server started at" meaning, this is acceptable.

Rejected: a `mod: {AlchemyMssp.Application, []}` callback. It never runs under `PluginLoader`.

Rejected: a long-lived `GenServer` holding the timestamp. It is a process with nothing to do, and a crash would lose the value.

Rejected: the VM start time alone. It goes stale, as the reviewer noted.

Rejected: `:erlang.statistics(:wall_clock)`. MSSP `UPTIME` is a Unix start time, not a duration.

### Decision: variable configuration and order

Settings are read **each time an `SB` is built**, not at `init/1`. Handler opts take precedence over app env:

| Setting | Handler opt | App env (`:alchemy_mssp`) | Default |
|---|---|---|---|
| server name | `:name` | `:name` | `"Alchemy"` |
| optional variables | `:variables` | `:variables` | `[]` |
| status source | `:status` | `:status` | `{AlchemyMssp.Status.Default, []}` |
| notify pid | `:notify` | — | `nil` |

`:variables` is an ordered list of `{name :: String.t(), value}`, where `value` is a `String.t()`, an `integer()` or a non-empty list of those, for example `[{"CODEBASE", "Alchemy"}, {"AREAS", ["east", "west"]}, {"CRAWL DELAY", 4}]`.
- Integers are sent in decimal.
- An unconfigured variable is absent from the payload (AC6).
- A list value is encoded as one `MSSP_VAR name` followed by one `MSSP_VAL value` per element, in list order (AC7).

Wire order is `NAME`, `PLAYERS`, `UPTIME`, then the configured variables in list order. The names `NAME`, `PLAYERS` and `UPTIME` are reserved: a configured entry with one of them is dropped, and the handler logs a warning. So each required variable appears exactly once (AC5).

Rejected: a fixed list of supported MSSP names. It would tie S6/S7 to a hard-coded set.

Rejected: a map for `:variables`. Order would not be deterministic.

### Decision: sanitisation drops the offending variable, and IAC is left to core

MSSP has no escape for its framing bytes. So when a variable's name or **any** of its values contains `NUL` (0), `MSSP_VAR` (1) or `MSSP_VAL` (2), the whole variable is dropped from that payload, and the handler logs one warning naming it, without the raw value.
- The same check drops an empty name, an empty list, and any value that is neither a binary nor an integer.
- If the configured `NAME` fails the check, the handler uses `"Alchemy"`.

`IAC` (255) is kept. Core doubles it to `IAC IAC`, which is lossless.

Rejected: escaping 0/1/2. MSSP defines no escape, so a client could not reverse it.

Rejected: dropping only the bad list element. A partial list silently misreports the variable.

### Decision: the S12 live boot uses the plugin's own `:peer` helper, and the default config is unchanged

S12 uses `AlchemyMssp.TestPeer.with_live_peer(overrides, callback)` in `apps/alchemy_mssp/test/support/test_peer.ex`. It is a copy of `AlchemyTelnet.TestPeer` with two differences:
- it sets `:alchemy_runtime, :plugins` to `[:alchemy_mssp]`;
- it also copies the `:alchemy_mssp` env.

The overrides are `{:alchemy_core, AlchemyCore.TcpListener, [port: mud_port, connection: [protocol_handlers: [:mssp]]]}`. Here `mud_port = Application.fetch_env!(:alchemy_core, :mud_port)`, and the test asserts it equals `String.to_integer(System.fetch_env!("MUD_PORT"))`.

Rejected: reusing `AlchemyTelnet.TestPeer`. It hard-codes `[:alchemy_telnet]`, and changing it would edit another plugin's files.

Rejected: enabling MSSP in `config/config.exs`. The `:test` listener binds port 0 anyway, and it would turn on a protocol by default.

## Interfaces

**App.** `apps/alchemy_mssp/mix.exs` is a copy of `apps/alchemy_telnet/mix.exs` with these differences:
- `app: :alchemy_mssp`;
- `env: [plugin_manifest: AlchemyMssp.Manifest]`;
- deps `[{:alchemy_core, in_umbrella: true}, {:alchemy_telnet, in_umbrella: true, only: :test}]`.

It has no `mod:`.

**Manifest.** `AlchemyMssp.Manifest` (`@behaviour Alchemy.Plugin`), `manifest/0`:

```elixir
%Alchemy.Plugin.Manifest{
  id: :mssp,
  version: "0.1.0",
  contract_version: Alchemy.Plugin.contract_version(),
  registrations: [
    %Alchemy.Plugin.Registration{type: :protocol_handlers, key: :mssp, owner: :mssp,
      module: AlchemyMssp.Handler, contract_version: Alchemy.Plugin.contract_version(),
      metadata: []}
  ],
  children: [AlchemyMssp.StartTime]
}
```

**Start time.** `AlchemyMssp.StartTime`:
- `child_spec/1` gives `id: AlchemyMssp.StartTime` and `start: {AlchemyMssp.StartTime, :start_link, [[]]}`.
- `start_link(_)` records `{AlchemyMssp, :started_at}` and returns `:ignore`.
- `started_at() :: integer | nil` reads the key.

**Payload builder.** `AlchemyMssp.Payload` is pure, with no process and no `AlchemyCore.*`:

```elixir
@spec build([{String.t(), String.t() | integer() | [String.t() | integer()]}]) ::
        {payload :: binary(), dropped :: [String.t()]}
```

It returns the `SB` body **without** `IAC SB 70` or `IAC SE`, which core adds along with the IAC escaping. It applies the sanitisation and list rules, keeps input order, and does not handle reserved names or `NAME` fallback.

**Handler.** `AlchemyMssp.Handler` (`@behaviour Alchemy.Protocol.Handler`) keeps no option state:
- `options/0` returns `[70]`.
- `init(opts)` returns `{:ok, %{opts: opts, notify: opts[:notify]}, [{:will, 70}]}`. It always offers `WILL 70` (AC2) and never raises.
- `negotiate/2`:

| Event (core calls this only on a state change) | Reply |
|---|---|
| `{:do, 70}` | `[{:will, 70}, {:subnegotiation, 70, payload}]`, with the payload built now |
| `{:dont, 70}`, `{:wont, 70}`, `{:timeout, 70}` | `[]` |
| `{:will, 70}` | `[]` (core refuses it with `DONT 70`) |
| any event for another option | `[]`, state unchanged, no notify |

  After each owned call, if `notify` is set, the handler sends `{:alchemy_mssp, :negotiated, event}`.
- `decode/2` always returns `{:pass, state}`, so a stray inbound `SB 70` is dropped by core (AC11), and sibling `SB`s pass untouched (AC9).
- `encode/2` always returns `:pass`. `output_transform/1` is not defined.

**Status.** `AlchemyMssp.Status` (the behaviour) and `AlchemyMssp.Status.Default`, as decided above.

## Data flow

1. Connection start: `init/1` → `[{:will, 70}]` → core sends `IAC WILL 70`, local side `:wantyes`.
2. Client `DO 70` → core sets `:yes` → `negotiate({:do, 70})` reads settings and the status source → `Payload.build/1` → `{:subnegotiation, 70, body}` → `Encoder.command/2` doubles 255 → `IAC SB 70 body IAC SE` on the wire.
3. Further `DO 70` → core drops it. `DONT 70` → core sends `WONT 70`, side `:no`. Next `DO 70` → back to step 2, with `WILL 70` sent first.

## Failure handling

- **The status source raises or exits.** The handler logs a warning and uses the default source for that field; the `SB` is still sent.
- **The `StartTime` key is missing.** `uptime` falls back to the VM start time.
- **A bad variable is configured.** The variable is dropped with a warning. A bad `NAME` falls back to the default. `init/1` never raises.
- **The client sends malformed or unexpected 70 traffic.** A stray `SB 70` is passed and dropped by core. A client `WILL 70` is refused by core. Repeat verbs are absorbed by core.

### Invariants

- No file outside `apps/alchemy_mssp/**` changes (except `mix.lock`, and only if Mix rewrites it).
- `alchemy_core`'s compiled `.app` dependency closure never reaches `:alchemy_mssp`; S1 asserts this. `:alchemy_telnet` is a test-only dep.
- The handler never answers, consumes or changes events for any option other than 70.
- The handler emits a `{:subnegotiation, 70, _}` only from a `{:do, 70}` call. Each such call emits exactly one, and core makes that call only when the local side moves from `:wantyes` or `:no` to `:yes`. After an `SB`, core's local state for 70 is `:yes`, and no `WONT 70` is ever handler-initiated.
- Inside an emitted `SB 70` body, bytes 0, 1 and 2 appear only as the handler's own 1/2 framing. Every 255 is doubled by core.
- `NAME`, `PLAYERS` and `UPTIME` appear exactly once in every `SB`, and are computed during the call that emits it.
- No hard-coded port. S12 reads `MUD_PORT`; everything else uses `:test_transport`.
- Every existing test stays green.

### Commands and setup

From the umbrella root:
1. `bin/setup`.
2. `set -a; . ./.env.worktree; set +a; mix test`.
3. `MIX_ENV=test mix compile --warnings-as-errors`.
4. `mix format --check-formatted`.

Postgres on `DB_PORT` is needed only because booting `:alchemy_core` starts `Alchemy.Repo`. `test_helper.exs` calls `setup_database!([])` through `apply/3`.

## Waves

The plan runs in four waves:
1. Task 1 scaffolds the app and writes every failing scenario test, S1–S12.
2. Task 2 builds the pure payload builder, and Task 3 builds the status source and start-time recorder. They run in parallel: they are independent and file-disjoint (`payload.ex` versus `status.ex`, `status/default.ex` and `start_time.ex`).
3. Task 4 builds the handler and manifest on top of both.
4. Task 5 writes the app README.

### Task 1. Scaffold `apps/alchemy_mssp` and write failing tests for S1–S12
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_mssp/mix.exs, apps/alchemy_mssp/.formatter.exs, apps/alchemy_mssp/test/test_helper.exs, apps/alchemy_mssp/test/support/test_peer.ex, apps/alchemy_mssp/test/support/fixtures.ex, apps/alchemy_mssp/test/mssp_registration_test.exs, apps/alchemy_mssp/test/mssp_offer_test.exs, apps/alchemy_mssp/test/mssp_subnegotiation_test.exs, apps/alchemy_mssp/test/mssp_refused_test.exs, apps/alchemy_mssp/test/mssp_required_vars_test.exs, apps/alchemy_mssp/test/mssp_optional_vars_test.exs, apps/alchemy_mssp/test/mssp_multi_value_test.exs, apps/alchemy_mssp/test/mssp_value_sanitization_test.exs, apps/alchemy_mssp/test/mssp_sibling_coexistence_test.exs, apps/alchemy_mssp/test/mssp_core_regression_test.exs, apps/alchemy_mssp/test/mssp_malformed_input_test.exs, apps/alchemy_mssp/test/mssp_live_boot_test.exs, mix.lock
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12

Create the app skeleton described under Interfaces: `mix.exs`, `.formatter.exs` and `test_helper.exs`, mirroring `apps/alchemy_telnet`. Add **no** `lib/` modules. Tests reach `AlchemyMssp.Manifest`, `.Handler`, `.Payload`, `.StartTime` and `.Status.Default` through `Module.concat` attributes and `apply/3`, so `MIX_ENV=test mix compile --warnings-as-errors` passes while every new test fails at runtime. That compile run also proves A1.

`test/support/fixtures.ex` contains:
- **`AlchemyMssp.TestStatus`, the stub source.** `players(agent)` and `uptime(agent)` read an `Agent` that holds `%{players: integer, uptime: integer}`. Do not write `@behaviour AlchemyMssp.Status`, because that module does not exist yet. Add `start(players, uptime) :: pid` and `put(pid, key, value)`. A stored `:raise` makes the matching callback raise `RuntimeError`.
- **`AlchemyMssp.TestWire`.** It has these helpers:
  - `recv_exact(wire, n)`;
  - `recv_until(wire, suffix, timeout)`;
  - `sb_body(bytes)`, which takes the bytes between `IAC SB 70` and `IAC SE` and turns `IAC IAC` back into 255;
  - `parse(body) :: [{name, [value]}]`, which splits on 1 and 2 bytes, in order;
  - `refute_bytes(wire, ms)`.

`test/support/test_peer.ex` holds `AlchemyMssp.TestPeer.with_live_peer/2`, as described in the S12 decision.

Unless a row says otherwise, use `AlchemyCore.TestPipeline.open(:test_transport, handlers: […], session: {AlchemyCore.TestSession, notify: self()})`. Let `opts = [status: {AlchemyMssp.TestStatus, agent}, name: "TestMUD", notify: self()]`, with the agent seeded `players: 3, uptime: 1_700_000_000`. Define two shorthands:
- `body(p, u)` = `<<1, "NAME", 2, "TestMUD", 1, "PLAYERS", 2, p, 1, "UPTIME", 2, u>>`;
- `SB(p, u)` = `<<255, 250, 70>> <> body(p, u) <> <<255, 240>>`.

Every connection with MSSP in its handler list first receives the 3-byte offer `<<255, 251, 70>>`, before the client sends anything. Each test reads it before it goes on.

| Id | Assertions |
|---|---|
| S1 | `async: true`. Assert that `Manifest.manifest()` has `id: :mssp`, a binary `version`, `contract_version == Alchemy.Plugin.contract_version()`, and `children == [AlchemyMssp.StartTime]`. `AlchemyCore.PluginLoader.load([:alchemy_mssp])` must return `{:ok, snap}` with exactly one `:protocol_handlers` registration: `key: :mssp`, `owner: :mssp`, `module: AlchemyMssp.Handler`, and `module.options() == [70]`. Assert that `snap.children` includes `%{id: :mssp}` with one spec. Walk the transitive `:applications` closure of `Application.app_dir(:alchemy_core, "ebin/alchemy_core.app")` (as T6 S1 does), and assert that `:alchemy_mssp` is absent from it. |
| S2 | `async: true`. Assert `{:ok, _, [{:will, 70}]} = Handler.init([])` and the same result for `Handler.init(opts)`. Over a connection with `[{Handler, opts}]`, the first bytes received, before the client sends anything, must be exactly `<<255, 251, 70>>`. |
| S3 | `async: true`. Use `[{Handler, opts}]`. **(a) First `DO`.** Send `IAC DO 70` and receive exactly `SB("3", "1700000000")`. Then assert silence for 200 ms (**no** `WONT 70`), `Connection.info(conn).options[70].local == :yes`, and `{:alchemy_mssp, :negotiated, {:do, 70}}`. **(b) Repeat `DO`.** Send `IAC DO 70` again. Assert silence for 200 ms, `refute_received {:alchemy_mssp, :negotiated, {:do, 70}}` (core did not call the handler), and that local is still `:yes`. **(c) Off and on again.** Set players to 4. Send `IAC DONT 70` and receive exactly `<<255, 252, 70>>` (the `WONT 70` sent by core), with local `:no`. Send `IAC DO 70` and receive exactly `<<255, 251, 70>> <> SB("4", "1700000000")`. Assert local is `:yes` and silence for 200 ms afterwards. |
| S4 | `async: true`. **Case A** uses `[{Handler, opts}]`: send `IAC DONT 70` and assert no bytes within 300 ms, `options[70].local == :no`, and `{:alchemy_mssp, :negotiated, {:dont, 70}}`. **Case B** opens with `negotiation_timeout_ms: 200` and sends nothing. Assert that no `<<255, 250, 70>>` arrives within 600 ms, that local is `:no`, and that `{:alchemy_mssp, :negotiated, {:timeout, 70}}` is received. |
| S5 | `mssp_required_vars_test.exs` is `async: false`, because one test touches `:persistent_term`. **(a) Two connections.** Open connection 1 and receive its offer, **then** set the agent to `players: 7, uptime: 1_700_000_100`, so the value cannot have been read at `init`. Send `DO 70`, parse it with `TestWire`, and assert that `NAME`, `PLAYERS` and `UPTIME` each appear exactly once, with `"7"` and `"1700000100"`. Set the agent to `8` and `1_700_000_200`. Open connection 2 with the same agent, send `DO 70`, and assert `"8"` and `"1700000200"`. **(b) Off and on again on one connection.** `DO 70` gives the current values. Change the agent. Send `DONT 70` (expect `<<255, 252, 70>>`), then `DO 70`, and expect `<<255, 251, 70>>` followed by an `SB` carrying the new values. **(c) The real sources.** `Status.Default.players([])` is a non-negative integer. With the `{AlchemyMssp, :started_at}` key erased, `Status.Default.uptime([])` equals the VM start time, is `<= System.os_time(:second)`, and is equal across two calls. Then `apply(StartTime, :start_link, [[]])` returns `:ignore`, and `uptime([])` now equals `StartTime.started_at()`, which lies between `System.os_time(:second)` readings taken just before and just after. Erase the key in `on_exit`. |
| S6 | `async: false`. Set `Application.put_env(:alchemy_mssp, :variables, [{"CODEBASE", "Alchemy"}])`, and restore the previous value in `on_exit`. Use `[{Handler, status: …, name: "TestMUD"}]` with no `:variables` opt. Send `DO 70` and assert the parsed variables are exactly `NAME`, `PLAYERS`, `UPTIME`, `{"CODEBASE", ["Alchemy"]}`, in that order, and that `"PORT"` does not appear in the body. On a **new connection**, after setting the env to `[{"CODEBASE", "Alchemy"}, {"PORT", 4000}, {"PLAYERS", "99"}]`, send `DO 70`. Assert `{"PORT", ["4000"]}` appears last and `PLAYERS` appears once with the stub's value. That shows the reserved name was dropped. |
| S7 | `async: false`. Set the app env `:variables` to `[{"AREAS", ["east", "west"]}, {"CRAWL DELAY", 4}]`. The raw `SB` body must end with exactly `<<1, "AREAS", 2, "east", 2, "west", 1, "CRAWL DELAY", 2, "4">>`, after `UPTIME`'s group. A pure `describe "payload"` block asserts that `Payload.build([{"AREAS", ["east", "west"]}])` returns `{<<1, "AREAS", 2, "east", 2, "west">>, []}`. |
| S8 | `async: false`. Write one case each for bytes 0, 1, 2 and 255, each on a new connection. Set `:variables` to `[{"CODEBASE", "Alchemy"}, {"BAD", <<"x", b, "y">>}]`, send `DO 70` and take the raw bytes between `IAC SB 70` and the final `IAC SE`. **Bytes 0, 1 and 2:** `"BAD"` must be absent, `CODEBASE` present, no 0 byte anywhere, the number of 1 bytes equal to the number of variables, and the number of 2 bytes equal to the number of values. Repeat with the bad byte in a list element (`{"BAD", ["ok", <<"a", b>>]}`) and in a name (`{<<"B", b>>, "v"}`), and assert the whole variable is dropped each time. **Byte 255:** every 255 in the raw body must be immediately followed by a second 255, and `TestWire.sb_body/1` must give back `<<"x", 255, "y">>` for `BAD`. A pure `describe "payload"` block asserts that `Payload.build([{"BAD", <<0>>}, {"OK", "v"}])` returns `{<<1, "OK", 2, "v">>, ["BAD"]}`. |
| S9 | `async: true`. Use `[{AlchemyTelnet.Handler, notify: self()}, {AlchemyMssp.Handler, opts}]`, with Telnet first. Receive the offer. Send `IAC DO 70 IAC DO 3` in one write, and receive exactly `SB("3", "1700000000") <> <<255, 251, 3>>`. Assert `{:alchemy_mssp, :negotiated, {:do, 70}}` and `{:alchemy_telnet, :negotiated, {:do, 3}, _}`. Assert `refute_received {:alchemy_mssp, :negotiated, {_, 3}}` and `refute_received {:alchemy_telnet, :negotiated, {_, 70}, _}`. Repeat with MSSP listed first and assert the same results. |
| S10 | `async: true`. Mirror `apps/alchemy_telnet/test/telnet_core_regression_test.exs` cases (a)–(d): split-write reassembly, `"x" 255 255 "y\r\n"` → `{:test_line, <<"x", 255, "y">>}`, a 4 KiB SB truncated to 1 024 bytes, and repeated refusal of option 99. Use `[{AlchemyTelnet.Handler, notify: self()}, {AlchemyCore.TestProtocol.Line, notify: self()}]`. Run each case twice: **(i)** with MSSP absent, and **(ii)** with `{AlchemyMssp.Handler, opts}` appended, after consuming the offer and sending `IAC DONT 70`, which is silent because the side was `:wantyes`. In both runs, assert identical replies and frames, that no `<<255, 250, 70>>` is ever received, and that run (i)'s `options` has no key 70. |
| S11 | `async: true`. Use `[{Handler, opts}, AlchemyCore.TestProtocol.Line]` and the `TestSession` notify. **(a) Stray inbound `SB`.** After the offer, send `IAC SB 70 <<1, "X", 2, "Y", 0, 255, 255>> IAC SE`, then `"after\r\n"`. Assert `Process.alive?(conn)`, `{:session_frame, _, {:test_line, "after"}}`, and that no bytes arrive within 200 ms (no `SB 70`, no reply). **(b) `DO` after `DONT`.** On a new connection, after the offer, send `IAC DONT 70` (silent), then `IAC DO 70`. Receive exactly `<<255, 251, 70>> <> SB("3", "1700000000")`, with local `:yes`. Then send `"next\r\n"` and assert `{:session_frame, _, {:test_line, "next"}}` and that the process is alive. **(c) A raising source.** With the agent's `players` set to `:raise`, send `DO 70`. Assert that a complete `SB` arrives with `PLAYERS` a decimal integer, and that the process is alive. |
| S12 | `async: false`. Read `mud_port`, assert it equals the env value, and precheck the port with a `:gen_tcp.listen`/`close`. Call `with_live_peer([{:alchemy_core, AlchemyCore.TcpListener, [port: mud_port, connection: [protocol_handlers: [:mssp]]]}], cb)`, and assert `{:ok, _}` and a listener pid. Connect from the parent with `:gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)`. Assert the unsolicited `<<255, 251, 70>>`, send `<<255, 253, 70>>`, and `recv` until the buffer ends with `<<255, 240>>`. Assert it starts with `<<255, 250, 70, 1, "NAME", 2>>` and that `PLAYERS` and `UPTIME` are decimal integers. Assert `UPTIME` equals `:peer.call(peer, :persistent_term, :get, [{AlchemyMssp, :started_at}])`. That proves the manifest child ran on boot (A3). Do not pin `PLAYERS`. |

Finish with `MIX_ENV=test mix compile --warnings-as-errors` and `mix format --check-formatted` passing, and every new test failing. Commit `mix.lock` only if Mix changed it.

### Task 2. Implement the pure MSSP payload builder
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_mssp/lib/alchemy_mssp/payload.ex
**Covers:** S7, S8

Implement `AlchemyMssp.Payload.build/1` as specified under Interfaces and in the sanitisation decision:
- one `<<1>> name` group per variable, then one `<<2>> value` per value, in input order;
- integers are rendered in decimal;
- a variable is dropped, and its name returned in `dropped`, if its name or any value contains 0, 1 or 2, or if its name is empty, its list is empty, or a value is neither a binary nor an integer;
- 255 passes through.

The module stays pure: no `Logger`, no app env, no `AlchemyCore.*`. Its `@moduledoc` states that core adds the framing and IAC escaping.

The `describe "payload"` blocks in `mssp_multi_value_test.exs` and `mssp_value_sanitization_test.exs` must pass. Do not edit Task 1 tests.

### Task 3. Implement the status source, default source and start-time recorder
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_mssp/lib/alchemy_mssp/status.ex, apps/alchemy_mssp/lib/alchemy_mssp/status/default.ex, apps/alchemy_mssp/lib/alchemy_mssp/start_time.ex
**Covers:** S5, S12

Implement the following per the source and UPTIME decisions:
- **`AlchemyMssp.Status`**, the behaviour.
- **`AlchemyMssp.Status.Default`.** `players/1` counts the active children of `AlchemyCore.ConnectionSupervisor`, with `0` on `:exit`. `uptime/1` returns the `{AlchemyMssp, :started_at}` value if set, otherwise the VM start time in Unix seconds.
- **`AlchemyMssp.StartTime`.** `child_spec/1`; `start_link/1`, which writes the key and returns `:ignore`; and `started_at/0`.

The `Status.Default` `@moduledoc` must state that `PLAYERS` is the user-approved open-connection stand-in until logins exist. Do not add a long-lived process or an app `mod:`.

S5(c) must pass. Do not edit Task 1 tests, and change nothing under `apps/alchemy_core`.

### Task 4. Implement the MSSP handler and manifest
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2, 3
**Files:** apps/alchemy_mssp/lib/alchemy_mssp/handler.ex, apps/alchemy_mssp/lib/alchemy_mssp/manifest.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12

Implement `AlchemyMssp.Manifest`, with `children: [AlchemyMssp.StartTime]`, and `AlchemyMssp.Handler` per Interfaces:
- `init/1` always returns `[{:will, 70}]`. The handler keeps no option state.
- `{:do, 70}` returns `[{:will, 70}, {:subnegotiation, 70, payload}]`. **Never** return `{:wont, 70}`: core settles every refusal and every `DONT` acknowledgement itself.
- Settings are resolved per `SB` (opt, then app env, then default), and so are the source values: call the source inside a `try`, and fall back to `Status.Default` with a `Logger.warning`.
- Build the list as `NAME`, `PLAYERS`, `UPTIME`, then the configured variables with reserved names removed (log a warning for each). If `NAME` fails sanitisation, fall back to `"Alchemy"`. Pass the list through `Payload.build/1`, and log one warning per dropped name without its value.
- Every other owned event returns `[]`.
- Notify only for option 70.
- `decode/2` and `encode/2` always pass.

Change nothing outside `apps/alchemy_mssp/lib/alchemy_mssp/`. Run `set -a; . ./.env.worktree; set +a; mix test`, `MIX_ENV=test mix compile --warnings-as-errors` and `mix format --check-formatted`. All of S1–S12 and every existing test must pass. Do not edit Task 1 tests. Failing silence assertions in S3(a) or S3(b) mean the handler is emitting a `WONT` or keeping its own state. Fix the handler, not the test.

### Task 5. Document the MSSP plugin
**Role:** tech-writer
**Tier:** pool
**Wave:** 4
**Depends on:** 2, 3, 4
**Files:** apps/alchemy_mssp/README.md
**Covers:** S1, S3, S5, S6, S7, S8, S12

Write `apps/alchemy_mssp/README.md`. It should cover:
- plugin ID `:mssp` and registration key `:mssp`;
- how to enable it: add `:alchemy_mssp` to `config :alchemy_runtime, :plugins` and `:mssp` to `connection: [protocol_handlers: [...]]`. It is off by default;
- the wire exchange: `WILL 70` on connect, then one `SB` when the client's `DO 70` turns the option on, after which MSSP stays on. A repeat `DO` is ignored (RFC 1143). A client that wants fresh data reconnects or sends `DONT 70` then `DO 70`;
- the `:name`, `:variables` and `:status` settings, with their precedence and an example;
- the list-value encoding;
- the reserved names;
- the sanitisation rule (variables containing bytes 0/1/2 are dropped; 255 is escaped by core);
- the `AlchemyMssp.Status` behaviour. State plainly that the default `PLAYERS` is the **open-connection count, a user-approved stand-in until logins exist**, which also counts crawlers and connections that have not logged in, and show how to plug in a real source;
- `UPTIME`: the server start time recorded by the `AlchemyMssp.StartTime` manifest child, falling back to the VM start time. Include the known limitation listed under Risks.

Do not touch code, tests or the root `README.md`.

## Risks

- **No refresh on one open connection without turning MSSP off.** By the user's decision, a client that keeps one connection and re-sends `DO 70` gets nothing. Crawlers reconnect, so they are unaffected. Clients that want a refresh must send `DONT 70` and then `DO 70`; the README says so.
- **PLAYERS over-counts.** It counts open sockets, including crawlers and connections that have not logged in. The user approved this stand-in until logins exist, and `AlchemyMssp.Status` is the replacement seam.
- **UPTIME start time.** It is recorded on each `PluginSupervisor` start. A restart of only that supervisor moves it forward, even though the VM and listener did not restart. When the plugin is not booted (handler-only tests), it falls back to the VM start time, which goes stale across in-VM restarts. Neither case affects a normal boot.
- **Assumption A3 fails.** If a manifest child returning `:ignore` is rejected, `StartTime` becomes a minimal `Task` child (`restart: :transient`) that writes the key and exits normally. The change stays inside the plugin.
- **Global state in tests.** S5 touches `:persistent_term`, and S6–S8 mutate the `:alchemy_mssp` env. They are `async: false` and restore state in `on_exit`.
- **Assumption A1 fails.** S9 and S10 switch to a local `[0, 3, 6]` fixture inside the new app.
- **Port contention (A2).** S12 binds `MUD_PORT`, and so do T6's S8, core's T3 S2 and any sibling that copies this pattern. The precheck fails loudly rather than flaking.
- **Parallel siblings.** No shared file is touched. The only possible merge surface is `mix.lock`.

## Unresolved

- Whether the `alchemy` release should include `:alchemy_mssp`, and whether it should be enabled by default, are product decisions, deliberately left out as T6 did.
- A root `README.md` section listing the #5 protocol plugins is deferred to one docs pass after the parallel siblings merge, to avoid conflicts.
