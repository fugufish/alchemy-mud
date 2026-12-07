# Plan: Protocol plugin: MSSP
**Status:** Draft
**Task:** T13 Protocol plugin: MSSP (#13)
**PRD:** GitHub issue #13@2b97cc4171c47280cd63793d89973a282deb9ab8

## Global constraints

Source of truth: issue #13 (epic #5) and `qa-plan.md` @ `b21bd124f706bc9d5988064ad0ef1cc671cbef69` (AC1–AC12, S1–S12). Every scenario is automated, and none is user-facing. There is no PRD, architecture or UX document (task path). No seed data, sign-off accounts, flags or `.maestro/signoff/*.local.json` are needed.

**Scope.** Add a new umbrella app, `apps/alchemy_mssp`. It is a T2 plugin that registers one `:protocol_handlers` handler owning MSSP (option 70). The handler offers `WILL 70` on connect and answers each `DO 70` with a freshly built `IAC SB 70 … IAC SE` carrying `NAME`, `PLAYERS`, `UPTIME` and any configured optional variables.

**Shared files: none are touched.** This is deliberate, because the sibling #5 plugins (NAWS, EOR, ECHO, CHARSET, MTTS, GMCP) are being built in parallel in their own `apps/alchemy_<name>`:
- `config/*.exs` is unchanged. The plugin is off by default, and its settings have code defaults, so no config entry is required.
- The root `mix.exs` is unchanged. `apps_path: "apps"` finds the new app on its own, and the releases are not edited.
- `apps/alchemy_core/**` is unchanged, both `lib` and `test`.
- `apps/alchemy_telnet/**` is unchanged. It is used only as a test-only dependency, through its public modules.
- The root `README.md` is unchanged. Plugin docs live in `apps/alchemy_mssp/README.md` (see Unresolved).
- `mix.lock` changes only if Mix rewrites it. `in_umbrella` deps do not appear in it, and no hex dependency is added.

If any task finds it must edit one of these files, it stops and reports. It does not make the edit.

Out of scope:
- any change to core negotiation, including a "point-in-time option" callback (see the repeat-`DO` decision);
- a core player, session or uptime subsystem. Only a small, injectable provider inside the plugin is added;
- turning the plugin on by default in `config/config.exs`, `:alchemy_runtime, :plugins` or the `alchemy` release;
- MSSP-over-GMCP, and the plaintext `MSSP-REQUEST` crawler form.

### Verified project facts

Checked on this worktree at `b21bd12`. These describe the current code; they are not proposals.

- `Alchemy.Protocol.Handler` (`apps/alchemy_core/lib/alchemy/protocol/handler.ex`) has the callbacks `options/0`, `init/1`, `negotiate/2`, `decode/2` and `encode/2`, plus the optional `output_transform/1`. A `negotiation_out` is `{:will | :wont | :do | :dont, byte}` or `{:subnegotiation, byte, iodata}`.
- `Negotiation.emit_one/2` sends `{:subnegotiation, opt, payload}` through `Encoder.command(:subnegotiation, …)`. That function doubles every `0xFF` in the payload (`encoder.ex:68-72`) and does nothing to bytes 0, 1 or 2.
- How `Negotiation` handles an owned option (`negotiation.ex`):
  - **Inbound positive verb.** On a `:yes` side it returns `[]` **without calling the handler**. On a `:wantyes` side it cancels the timer, sets `:yes` and calls the handler. On a `:no` side it sets `:requested` and calls the handler, then refuses the option if the side is still `:requested` afterwards.
  - **Inbound negative verb.** On a `:no` side it is ignored. On a `:wantyes` side it sets `:no` and calls the handler. On a `:yes` side it sets `:no`, sends the negative reply itself and then calls the handler.
  - **`emit_one` of a positive verb.** On `:yes`/`:wantyes` it is suppressed. On `:requested` it sets `:yes` and sends. On `:no` it sets `:wantyes`, sends and arms the timer.
  - **`emit_one` of a negative verb.** On a non-`:no` side it sets `:no` and sends. On `:no` it is suppressed.
  - **Timer.** When it fires on `:wantyes`, the side becomes `:no` and the handler gets `{:timeout, opt}`.
- `Connection` offers every line, subnegotiation and command event to every handler's `decode/2` in turn. A subnegotiation that every handler passes is dropped (`connection.ex:325`). An unowned positive verb is refused by core with `WONT`/`DONT`.
- `TcpListener` resolves `connection: [protocol_handlers: [key]]` through `PluginRegistry.fetch(:protocol_handlers, key)` and starts each handler as `{registration.module, registration.metadata}` (`tcp_listener.ex:54-67`). So `init/1` receives the registration metadata, which is `[]` here. Tests pass `{module, opts}` directly through `:handlers`.
- **No core source for player count or uptime exists.** Nothing in `apps/alchemy_core/lib` or `apps/alchemy_runtime/lib` counts players or sessions or records a start time. The closest public fact is that every connection runs as a `:temporary` child of the named `AlchemyCore.ConnectionSupervisor` (`connection.ex:11,43`), and `DynamicSupervisor.count_children/1` is standard OTP.
- `apps/alchemy_telnet` (T6) is the template:
  - `mix.exs` has `elixirc_paths(:test) == ["lib", "test/support"]` and `env: [plugin_manifest: AlchemyTelnet.Manifest]`.
  - `test_helper.exs` calls `Alchemy.TestSupport.setup_database!([])` through `apply/3`.
  - `AlchemyTelnet.TestPeer.with_live_peer/2` (`test/support/test_peer.ex`) hard-codes `:alchemy_runtime, :plugins` to `[:alchemy_telnet]`.
  - `AlchemyTelnet.Handler` owns `[0, 3, 6]`, answers `DO 3` with `WILL 3`, and sends `{:alchemy_telnet, :negotiated, event, q_state}` to `opts[:notify]` for owned options only.
  - `telnet_core_regression_test.exs` is the S10 template.
- In `:test`, `config/runtime.exs` binds the listener to port 0 and sets `:alchemy_core, :mud_port` from the required `MUD_PORT` (`.env.worktree`). Nothing has a default port.
- `AlchemyCore.TestPipeline` (`open(:test_transport, overrides)`, `send_bytes/2`, `recv/2`, `conn_pid/1`), `AlchemyCore.TestProtocol.Line` (`{:test_line, bin}` frames) and `AlchemyCore.TestSession` (sends `{:session_frame, conn, frame}` to `notify`) are compiled into the test path of in-umbrella dependants. T6 proved this as its assumption A1.

### Assumptions to verify (Task 1)

- **A1.** A test-only umbrella dep, `{:alchemy_telnet, in_umbrella: true, only: :test}`, compiles under `MIX_ENV=test`, and `AlchemyTelnet.Handler` is callable from `apps/alchemy_mssp` tests. Task 1 proves it with `MIX_ENV=test mix compile --warnings-as-errors`. If it fails, S9 falls back to a local fixture that owns `[0, 3, 6]` and answers `DO 3` with `WILL 3`, as the QA plan allows ("or an equivalent fixture").
- **A2.** Umbrella `mix test` runs one app at a time, so S12 here and T6's S8 never bind `MUD_PORT` together. S12 still prechecks that the port is free.

### Decision: every `DO 70` draws `[WILL 70, SB 70 …, WONT 70]`, leaving the option off (the TIMING-MARK pattern)

Core never calls the handler for a positive verb on a `:yes` side. If MSSP left core's local state for 70 at `:yes` after sending its `SB`, a second `DO 70` would be swallowed and AC3/AC5 would fail. That is the exact QA risk. The handler therefore answers every `{:do, 70}` with:

```elixir
[{:will, 70}, {:subnegotiation, 70, payload}, {:wont, 70}]
```

Here is how core processes that, step by step:
- **First `DO 70`, answering our offer.** The side goes `:wantyes` → `:yes`, so the `WILL` is suppressed (it was already sent by `init/1`). Then `SB` goes out, and then `WONT` (`:yes` → `:no`). Wire: `IAC SB 70 … IAC SE IAC WONT 70`.
- **Later `DO 70`.** The side goes `:no` → `:requested`, and the `WILL` is sent (`:requested` → `:yes`). Then `SB`, then `WONT`. Wire: `IAC WILL 70 IAC SB 70 … IAC SE IAC WONT 70`.
- **Afterwards.** A peer `DONT 70` answering our `WONT` reaches a `:no` side and core ignores it, so negotiation is bounded and cannot loop. Core's local state for 70 is `:no` after every handler call.

The payload is built inside `negotiate/2`, so `PLAYERS`/`UPTIME` are read at send time.

Rejected: leaving 70 at `:yes` (a plain Q-method-style option). The second `DO 70` would be suppressed and serve no fresh data, which is the bug the QA risk names.

Rejected: a core change, such as a `point_in_time_options/0` callback. It would give a cleaner wire, but it edits the frozen T3 `Negotiation` contract in `alchemy_core`, a shared file that every parallel #5 plugin depends on. T6 rejected the same change for TIMING-MARK, and the controller confirmed that choice.

Rejected: answering a repeat request only after a `DONT 70`/`DO 70` cycle. That is RFC-1143-correct, but a bare repeat `DO` would get nothing, which fails the brief's "repeat DO 70 sends a fresh SB".

### Decision: `PLAYERS`/`UPTIME` come from an injectable `AlchemyMssp.Status` provider

No core source exists (see the facts above), so the plugin defines a small behaviour and adds no core subsystem:

```elixir
defmodule AlchemyMssp.Status do
  @callback players(arg :: term()) :: non_neg_integer()
  @callback uptime(arg :: term()) :: non_neg_integer()   # Unix seconds of server start, per the MSSP spec
end
```

The provider is chosen from the first of these that is present:
1. the handler opt `status: {module, arg}`;
2. `Application.get_env(:alchemy_mssp, :status)` (`{module, arg}`);
3. `{AlchemyMssp.Status.Default, []}`.

`AlchemyMssp.Status.Default` works as follows:
- **`players/1`** returns `DynamicSupervisor.count_children(AlchemyCore.ConnectionSupervisor).active`. It catches `:exit` (for example, when the supervisor is not running) and returns `0`.
  - **Assumption:** until a login/session concept exists, an open connection counts as a player. This over-counts unauthenticated sockets, crawlers included. Revisit it when a session or account subsystem lands; the behaviour lets that change without touching the handler.
- **`uptime/1`** returns the VM start time in Unix seconds: `:erlang.convert_time_unit(:erlang.system_info(:start_time) + :erlang.time_offset(), :native, :second)`. It is stable across calls, and it is not "seconds since start", which the spec does not use.

The provider is called in `negotiate/2` on each `DO 70` and never cached in handler state. If a provider call raises or exits, the handler logs a warning and uses `AlchemyMssp.Status.Default`'s value for that field, so a broken provider can never crash a connection (AC11).

Tests inject `AlchemyMssp.TestStatus`, whose `arg` is an `Agent` pid holding `%{players: n, uptime: t}`. This keeps S3/S5 `async: true` and lets them change the values between two `DO 70`s.

Rejected: a module-only provider (no `arg`) backed by global state. Async tests would race on it.

Rejected: adding `players/0` or `started_at/0` to `alchemy_core`. That creates a new core subsystem in a shared app, which the brief forbids.

Rejected: reading `:erlang.statistics(:wall_clock)` as "uptime seconds". MSSP `UPTIME` is the Unix start time, not a duration.

### Decision: variable configuration and order

Settings are read **on each `DO 70`**, not at `init/1`, so app env changes take effect on the next request. Handler opts take precedence over app env:

| Setting | Handler opt | App env (`:alchemy_mssp`) | Default |
|---|---|---|---|
| server name | `:name` | `:name` | `"Alchemy"` |
| optional variables | `:variables` | `:variables` | `[]` |
| status provider | `:status` | `:status` | `{AlchemyMssp.Status.Default, []}` |
| notify pid | `:notify` | — | `nil` |

`:variables` is an ordered list of `{name :: String.t(), value}`, where `value` is a `String.t()`, an `integer()` or a non-empty list of those, for example `[{"CODEBASE", "Alchemy"}, {"AREAS", ["east", "west"]}, {"CRAWL DELAY", 4}]`.
- Integers are sent in decimal.
- An unconfigured variable is simply absent from the payload (AC6).
- A list value is encoded as one `MSSP_VAR name` followed by one `MSSP_VAL value` per element, in list order (AC7).

Wire order is `NAME`, `PLAYERS`, `UPTIME`, then the configured variables in list order. The names `NAME`, `PLAYERS` and `UPTIME` are reserved: a configured entry with a reserved name is dropped, and the handler logs a warning. The three required variables are therefore always present exactly once (AC5).

Rejected: a fixed list of supported MSSP variable names. The QA risk notes that this would make S6/S7 depend on a hard-coded set. Any name is allowed, and it is subject only to sanitisation.

Rejected: a map for `:variables`. Order would not be deterministic, and S7 asserts the exact byte layout.

### Decision: sanitisation drops the offending variable, and IAC is left to core

MSSP has no escape for its framing bytes. So when a variable's name or **any** of its values contains `NUL` (0), `MSSP_VAR` (1) or `MSSP_VAL` (2), the whole variable is dropped from that payload, and the handler logs one warning naming it, without the raw value.
- The same check drops an empty name, an empty list, and any value that is neither a binary nor an integer.
- If the configured `NAME` fails the check, the handler uses the default `"Alchemy"`, so the required variable stays present.

`IAC` (255) is **not** dropped. Core's `Encoder.command(:subnegotiation, …)` doubles it to `IAC IAC`, which is lossless, and the client undoes the doubling. S8's 255 case asserts that every 255 inside the `SB` body is doubled, and that the original value comes back after undoubling.

Rejected: escaping 0/1/2. MSSP defines no escape, so a client could not reverse it.

Rejected: dropping only the bad element of a list. A partial list silently misreports the variable.

Rejected: validating at config load. Settings are read per request (see above), so there is no load step; checking at build time covers both app env and opts.

### Decision: the S12 live boot uses the plugin's own `:peer` helper, and the default config is unchanged

S12 uses `AlchemyMssp.TestPeer.with_live_peer(overrides, callback)` in `apps/alchemy_mssp/test/support/test_peer.ex`. It is a copy of `AlchemyTelnet.TestPeer` with two differences:
- it sets `:alchemy_runtime, :plugins` to `[:alchemy_mssp]`;
- it copies the `:alchemy_mssp` env, in addition to the env T6 copies.

The overrides are `{:alchemy_core, AlchemyCore.TcpListener, [port: mud_port, connection: [protocol_handlers: [:mssp]]]}`. Here `mud_port = Application.fetch_env!(:alchemy_core, :mud_port)`, and the test asserts it equals `String.to_integer(System.fetch_env!("MUD_PORT"))`. No port is ever written as a literal.

Rejected: reusing `AlchemyTelnet.TestPeer`. It hard-codes `[:alchemy_telnet]`, and parameterising it would mean editing another plugin's files.

Rejected: enabling MSSP in `config/config.exs`. The `:test` listener binds port 0 anyway, it would break `plugin_list_test.exs`, and it would turn on a protocol by default.

### Package and interfaces

**App.** `apps/alchemy_mssp/mix.exs` is a copy of `apps/alchemy_telnet/mix.exs` with these differences:
- `app: :alchemy_mssp`;
- `env: [plugin_manifest: AlchemyMssp.Manifest]`;
- deps `[{:alchemy_core, in_umbrella: true}, {:alchemy_telnet, in_umbrella: true, only: :test}]`.

It has no `mod:` and starts no processes.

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
  ]
}
```

**Payload builder.** `AlchemyMssp.Payload` is pure, with no process and no reference to `AlchemyCore.*`:

```elixir
@spec build([{String.t(), String.t() | integer() | [String.t() | integer()]}]) ::
        {payload :: binary(), dropped :: [String.t()]}
```

It returns the `SB` body **without** `IAC SB 70` or `IAC SE`, because core frames and IAC-escapes it. It applies the sanitisation and list rules above, keeps input order, and reports the names it dropped. It does not handle reserved names or `NAME` fallback; the handler does that before calling it.

**Handler.** `AlchemyMssp.Handler` (`@behaviour Alchemy.Protocol.Handler`):
- `options/0` returns `[70]`.
- `init(opts)` returns `{:ok, %{opts: opts, notify: opts[:notify]}, [{:will, 70}]}`. It always offers `WILL 70` (AC2), and it validates nothing that would make `init` raise.
- `negotiate/2`:

| Event | Reply |
|---|---|
| `{:do, 70}` | `[{:will, 70}, {:subnegotiation, 70, payload}, {:wont, 70}]`, with the payload built now |
| `{:dont, 70}`, `{:wont, 70}`, `{:timeout, 70}` | `[]` |
| `{:will, 70}` | `[]` (core refuses it with `DONT 70`; the server never asks the client to do MSSP) |
| any event for another option | `[]`, state unchanged, no notify (this clause is defensive; core never routes one here) |

  After each owned call, if `notify` is set, the handler sends `{:alchemy_mssp, :negotiated, event}`.
- `decode/2` always returns `{:pass, state}`. A stray inbound `SB 70` therefore falls through, and core drops it (AC11). Sibling `SB`s also pass untouched (AC9).
- `encode/2` always returns `:pass`. `output_transform/1` is not defined.

**Status.** `AlchemyMssp.Status` (the behaviour) and `AlchemyMssp.Status.Default`, as specified above.

### Invariants

- No file outside `apps/alchemy_mssp/**` changes (except `mix.lock`, and only if Mix rewrites it). In particular, `config/**`, the root `mix.exs`, `README.md`, `apps/alchemy_core/**` and `apps/alchemy_telnet/**` are untouched.
- `alchemy_core`'s compiled `.app` dependency closure never reaches `:alchemy_mssp`; S1 asserts this. `:alchemy_telnet` is a test-only dep and is reached only through `AlchemyTelnet.Handler`.
- The handler never answers, consumes or changes events for any option other than 70. Core's local state for 70 is `:no` after every handler call.
- Inside an emitted `SB 70` body, bytes 0, 1 and 2 appear only as the handler's own framing (1 and 2), and never inside a name or value. Every 255 is doubled by core.
- `NAME`, `PLAYERS` and `UPTIME` each appear exactly once in every `SB`, and are computed during the `negotiate/2` call that emits it.
- No test or code hard-codes a port. S12 reads `MUD_PORT`; everything else uses `:test_transport` or binds port 0.
- Every existing test (T29, T2, T3, T6, T32 and the rest) stays green.

### Commands and setup

From the umbrella root:
1. `bin/setup`.
2. `set -a; . ./.env.worktree; set +a; mix test`.
3. `MIX_ENV=test mix compile --warnings-as-errors`.
4. `mix format --check-formatted`.

A Postgres instance on `DB_PORT` is needed only because booting `:alchemy_core` starts `Alchemy.Repo`. `test_helper.exs` calls `setup_database!([])` through `apply/3`, as T6 does.

## Waves

The plan runs in four waves:
1. Task 1 scaffolds the app and writes every failing scenario test, S1–S12.
2. Task 2 builds the pure payload builder, and Task 3 builds the status provider. They run in parallel: they are independent and file-disjoint (`lib/alchemy_mssp/payload.ex` versus `lib/alchemy_mssp/status.ex` and `lib/alchemy_mssp/status/default.ex`).
3. Task 4 builds the handler and manifest on top of both.
4. Task 5 writes the app README.

### Task 1. Scaffold `apps/alchemy_mssp` and write failing tests for S1–S12
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_mssp/mix.exs, apps/alchemy_mssp/.formatter.exs, apps/alchemy_mssp/test/test_helper.exs, apps/alchemy_mssp/test/support/test_peer.ex, apps/alchemy_mssp/test/support/fixtures.ex, apps/alchemy_mssp/test/mssp_registration_test.exs, apps/alchemy_mssp/test/mssp_offer_test.exs, apps/alchemy_mssp/test/mssp_subnegotiation_test.exs, apps/alchemy_mssp/test/mssp_refused_test.exs, apps/alchemy_mssp/test/mssp_required_vars_test.exs, apps/alchemy_mssp/test/mssp_optional_vars_test.exs, apps/alchemy_mssp/test/mssp_multi_value_test.exs, apps/alchemy_mssp/test/mssp_value_sanitization_test.exs, apps/alchemy_mssp/test/mssp_sibling_coexistence_test.exs, apps/alchemy_mssp/test/mssp_core_regression_test.exs, apps/alchemy_mssp/test/mssp_malformed_input_test.exs, apps/alchemy_mssp/test/mssp_live_boot_test.exs, mix.lock
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12

Create the app skeleton described under "Package and interfaces": `mix.exs`, `.formatter.exs` and `test_helper.exs`, mirroring `apps/alchemy_telnet`. Add **no** `lib/` modules. Tests reach `AlchemyMssp.Manifest`, `AlchemyMssp.Handler`, `AlchemyMssp.Payload` and `AlchemyMssp.Status.Default` through `Module.concat` module attributes and `apply/3`, so that `MIX_ENV=test mix compile --warnings-as-errors` passes while every new test fails at runtime. This is the T6 Task 1 pattern, and the compile run proves A1.

`test/support/fixtures.ex` contains:
- **`AlchemyMssp.TestStatus`.** It implements the provider callbacks `players(agent)` and `uptime(agent)` by reading an `Agent` that holds `%{players: integer, uptime: integer}`. Do not write `@behaviour AlchemyMssp.Status`, because that module does not exist yet. Plain functions are enough. Add `start(players, uptime) :: pid` and `put(pid, key, value)`. When a stored value is `:raise`, the matching callback raises `RuntimeError`; S11(c) uses this.
- **`AlchemyMssp.TestWire`.** It has these helpers:
  - `recv_exact(wire, n)`, as in T6;
  - `recv_until(wire, suffix, timeout)`, which collects bytes until the buffer ends with `suffix`;
  - `sb_body(bytes)`, which takes the bytes between `IAC SB 70` and `IAC SE` and turns `IAC IAC` back into 255;
  - `parse(body) :: [{name, [value]}]`, which splits on 1 and 2 bytes, in order;
  - `refute_bytes(wire, ms)`.

`test/support/test_peer.ex` holds `AlchemyMssp.TestPeer.with_live_peer/2`, as described in the S12 decision.

Unless a row says otherwise, use `AlchemyCore.TestPipeline.open(:test_transport, handlers: […], session: {AlchemyCore.TestSession, notify: self()})`. Let `opts = [status: {AlchemyMssp.TestStatus, agent}, name: "TestMUD", notify: self()]`, with the agent seeded `players: 3, uptime: 1_700_000_000`. Let `REQ` be `<<1, "NAME", 2, "TestMUD", 1, "PLAYERS", 2, "3", 1, "UPTIME", 2, "1700000000">>`. Every test opened with MSSP first receives the 3-byte offer `IAC WILL 70` before it sends anything.

| Id | Assertions |
|---|---|
| S1 | `async: true`. Assert that `Manifest.manifest()` has `id: :mssp`, a binary `version`, and `contract_version == Alchemy.Plugin.contract_version()`. `AlchemyCore.PluginLoader.load([:alchemy_mssp])` must return `{:ok, snap}` with exactly one `:protocol_handlers` registration: `key: :mssp`, `owner: :mssp`, `module: AlchemyMssp.Handler`, and `module.options() == [70]`. Walk the transitive `:applications` closure of `Application.app_dir(:alchemy_core, "ebin/alchemy_core.app")` (as `dependency_graph_test.exs` and T6 S1 do), and assert that `:alchemy_mssp` is absent from it. |
| S2 | `async: true`. Assert `{:ok, _state, [{:will, 70}]} = Handler.init([])` and the same result for `Handler.init(opts)`. Over a connection with `handlers: [{Handler, opts}]`, the first bytes received, before the client sends anything, must be exactly `<<255, 251, 70>>`. |
| S3 | `async: true`. Use `handlers: [{Handler, opts}]`. Send `IAC DO 70` and receive exactly `<<255, 250, 70>> <> REQ <> <<255, 240, 255, 252, 70>>`. Assert `Connection.info(conn).options[70].local == :no`. Send `IAC DONT 70` and assert silence for 200 ms. Set players to 4, then send a second, independent `IAC DO 70`. Receive exactly `<<255, 251, 70, 255, 250, 70>>` followed by the body with `"4"` for PLAYERS, then `<<255, 240, 255, 252, 70>>`. Assert local is `:no` again. Finally, send a third `IAC DO 70` with **no** `DONT` in between, and assert a third full `WILL`/`SB`/`WONT` reply. That bare repeat is the case the QA risk names. |
| S4 | `async: true`. Case A uses `[{Handler, opts}]`: send `IAC DONT 70` and assert no bytes within 300 ms, `options[70].local == :no`, and `{:alchemy_mssp, :negotiated, {:dont, 70}}`. Case B opens with `negotiation_timeout_ms: 200` and sends nothing. Assert that no `<<255, 250, 70>>` arrives within 600 ms, that `options[70].local == :no`, and that `{:alchemy_mssp, :negotiated, {:timeout, 70}}` is received. |
| S5 | `async: true`. Use `[{Handler, opts}]`. **After** the connection is open and the offer has arrived, set the agent to `players: 7, uptime: 1_700_000_100`. This proves values are read at send time, not at `init`. Send `DO 70`, parse the `SB` with `TestWire`, and assert that `NAME`, `PLAYERS` and `UPTIME` are each present exactly once, with `"7"` and `"1700000100"`. Set the agent to `players: 8, uptime: 1_700_000_200`, send `DO 70` again, and assert the new values differ from the first response. Pure provider check: `Status.Default.players([])` is a non-negative integer. `Status.Default.uptime([])` is a positive integer, `<= System.os_time(:second)`, and equal across two calls 50 ms apart. |
| S6 | `async: false`. Use `Application.put_env(:alchemy_mssp, :variables, [{"CODEBASE", "Alchemy"}])`, and restore the previous value in `on_exit`. Use `handlers: [{Handler, status: …, name: "TestMUD"}]` with no `:variables` opt. Send `DO 70` and assert the parsed variables are exactly `NAME`, `PLAYERS`, `UPTIME`, `{"CODEBASE", ["Alchemy"]}`, in that order. Assert `"PORT"` does not appear in the body. Then set the env to `[{"CODEBASE", "Alchemy"}, {"PORT", 4000}]`, send a second `DO 70` on the same connection, and assert `{"PORT", ["4000"]}` now appears last. This also shows config is read per request. Also assert that a reserved name in the env (`{"PLAYERS", "99"}`) does not duplicate or override `PLAYERS`. |
| S7 | `async: false`. Set the app env `:variables` to `[{"AREAS", ["east", "west"]}, {"CRAWL DELAY", 4}]`. The raw `SB` body must contain exactly `<<1, "AREAS", 2, "east", 2, "west", 1, "CRAWL DELAY", 2, "4">>` after `UPTIME`'s group. A pure `describe "payload"` block asserts that `Payload.build([{"AREAS", ["east", "west"]}])` returns `{<<1, "AREAS", 2, "east", 2, "west">>, []}` and that the order is kept. |
| S8 | `async: false`. Write one case each for bytes 0, 1, 2 and 255. For each, set `:variables` to `[{"CODEBASE", "Alchemy"}, {"BAD", <<"x", b, "y">>}]`, send `DO 70` and take the raw bytes between `IAC SB 70` and the final `IAC SE`. **Bytes 0, 1 and 2:** `"BAD"` must be absent from the parsed variables, `CODEBASE` must be present, and the raw body must contain no 0 byte and no 1 or 2 byte other than the variable/value separators. That means the number of 1 bytes equals the number of variables and the number of 2 bytes equals the number of values. Repeat with the bad byte in a list element (`{"BAD", ["ok", <<"a", b>>]}`) and in a name (`{<<"B", b>>, "v"}`), and assert the whole variable is dropped each time. **Byte 255:** every 255 in the raw body must be immediately followed by a second 255. `TestWire.sb_body/1` must give back `<<"x", 255, "y">>` as `BAD`'s value. A pure `describe "payload"` block asserts the drop list: `Payload.build([{"BAD", <<0>>}, {"OK", "v"}])` returns `{<<1, "OK", 2, "v">>, ["BAD"]}`. |
| S9 | `async: true`. Use `handlers: [{AlchemyTelnet.Handler, notify: self()}, {AlchemyMssp.Handler, opts}]`, with Telnet first. Receive `IAC WILL 70`. Send `IAC DO 70 IAC DO 3` in one write. Receive exactly `<<255, 250, 70>> <> REQ <> <<255, 240, 255, 252, 70, 255, 251, 3>>`. Assert `{:alchemy_mssp, :negotiated, {:do, 70}}` and `{:alchemy_telnet, :negotiated, {:do, 3}, _}`. Assert `refute_received {:alchemy_mssp, :negotiated, {_, 3}}` and `refute_received {:alchemy_telnet, :negotiated, {_, 70}, _}`. Repeat with MSSP listed first and assert the same results. |
| S10 | `async: true`. Mirror `apps/alchemy_telnet/test/telnet_core_regression_test.exs` cases (a)–(d): split-write reassembly, `"x" 255 255 "y\r\n"` → `{:test_line, <<"x", 255, "y">>}`, a 4 KiB SB truncated to 1 024 bytes, and repeated refusal of option 99. Use `[{AlchemyTelnet.Handler, notify: self()}, {AlchemyCore.TestProtocol.Line, notify: self()}]`. Run each case twice: **(i)** with MSSP absent, and **(ii)** with `{AlchemyMssp.Handler, opts}` appended, after consuming the 3-byte `WILL 70` offer and then sending `IAC DONT 70`. In both runs, assert identical replies and frames, that no `<<255, 250, 70>>` is ever received, and that run (i)'s `Connection.info(conn).options` has no key 70. |
| S11 | `async: true`. Use `[{Handler, opts}, AlchemyCore.TestProtocol.Line]` and the `TestSession` notify. (a) After the offer, send `IAC SB 70 <<1, "X", 2, "Y", 0, 255, 255>> IAC SE`, then `"after\r\n"`. Assert `Process.alive?(conn)`, `{:session_frame, _, {:test_line, "after"}}`, and that no `SB 70` was sent. (b) On a fresh connection, send `IAC DONT 70`, then `IAC DO 70`. Receive the full `WILL`/`SB`/`WONT` reply, then send `"next\r\n"`. Assert `{:session_frame, _, {:test_line, "next"}}` and that the process is alive. (c) With the agent's `players` set to `:raise`, send `DO 70` and assert that a complete `SB` arrives, with `PLAYERS` a decimal integer, and that the process is alive. |
| S12 | `async: false`. Read `mud_port` and assert it equals the env value. Precheck the port with a `:gen_tcp.listen`/`close`. Call `with_live_peer([{:alchemy_core, AlchemyCore.TcpListener, [port: mud_port, connection: [protocol_handlers: [:mssp]]]}], cb)`, and assert `{:ok, _}` and a listener pid. Connect from the parent with `:gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)`. Assert the unsolicited `<<255, 251, 70>>`, send `<<255, 253, 70>>`, and `recv` until the buffer ends with `<<255, 240, 255, 252, 70>>`. Assert it starts with `<<255, 250, 70, 1, "NAME", 2>>` and that the parsed variables include `PLAYERS` and `UPTIME` as decimal integers. Do not pin the values, because the default provider is live. |

Finish with `MIX_ENV=test mix compile --warnings-as-errors` and `mix format --check-formatted` passing, and every new test failing. Commit `mix.lock` only if Mix changed it.

### Task 2. Implement the pure MSSP payload builder
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_mssp/lib/alchemy_mssp/payload.ex
**Covers:** S7, S8

Implement `AlchemyMssp.Payload.build/1` exactly as specified under "Package and interfaces" and the sanitisation decision:
- one `<<1>> name` group per variable, then one `<<2>> value` per value, in input order;
- integers are rendered in decimal;
- a variable is dropped, and its name returned in `dropped`, if its name or any value contains 0, 1 or 2, or if its name is empty, its list is empty, or a value is neither a binary nor an integer;
- 255 passes through untouched.

The module stays pure: no `Logger`, no app env, no `AlchemyCore.*`. Its `@moduledoc` states that core IAC-escapes the result.

The `describe "payload"` blocks in `mssp_multi_value_test.exs` and `mssp_value_sanitization_test.exs` must pass. Do not edit Task 1 tests.

### Task 3. Implement the status provider behaviour and default provider
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_mssp/lib/alchemy_mssp/status.ex, apps/alchemy_mssp/lib/alchemy_mssp/status/default.ex
**Covers:** S5, S12

Implement the `AlchemyMssp.Status` behaviour and `AlchemyMssp.Status.Default` per the provider decision:
- `players/1` counts the active children of `AlchemyCore.ConnectionSupervisor` and returns `0` on `:exit`;
- `uptime/1` returns the VM start time in Unix seconds and is stable across calls.

Document the "a connection counts as a player" assumption in the `@moduledoc`. Add no process and no app env reads.

The pure provider assertions in `mssp_required_vars_test.exs` must pass. Do not edit Task 1 tests, and change nothing under `apps/alchemy_core`.

### Task 4. Implement the MSSP handler and manifest
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2, 3
**Files:** apps/alchemy_mssp/lib/alchemy_mssp/handler.ex, apps/alchemy_mssp/lib/alchemy_mssp/manifest.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12

Implement `AlchemyMssp.Manifest` and `AlchemyMssp.Handler` per "Package and interfaces" and the decisions:
- `init/1` always returns `[{:will, 70}]`.
- Every `{:do, 70}` returns `[{:will, 70}, {:subnegotiation, 70, payload}, {:wont, 70}]`. Settings are resolved per request (opt, then app env, then default), and so are the provider values: call the provider inside a `try`, and fall back to `Status.Default` with a `Logger.warning`.
- Build the variable list as `NAME`, `PLAYERS`, `UPTIME`, then the configured variables with reserved names removed (log a warning for each one removed). If `NAME` fails sanitisation, fall back to `"Alchemy"`. Pass the list through `Payload.build/1`, and log one warning per dropped name without its value.
- Every other owned event returns `[]`.
- Notify only for option 70.
- `decode/2` and `encode/2` always pass.

Change nothing outside `apps/alchemy_mssp/lib/alchemy_mssp/`. Run `set -a; . ./.env.worktree; set +a; mix test`, `MIX_ENV=test mix compile --warnings-as-errors` and `mix format --check-formatted`. All of S1–S12 and every existing test must pass. Do not edit Task 1 tests. A failing bare-repeat case in S3 is a handler bug, not a reason to loosen the test.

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
- the wire exchange, including the `WILL 70`/`SB`/`WONT 70` reply to every `DO 70`, and why (a fresh snapshot each time, and core settles the option state);
- the `:name`, `:variables` and `:status` settings, with their precedence and an example;
- the list-value encoding;
- the reserved names;
- the sanitisation rule (variables with bytes 0/1/2 are dropped; 255 is escaped by core);
- the `AlchemyMssp.Status` behaviour, and the default provider's "connection = player" assumption.

Do not touch code, tests or the root `README.md`.

## Risks

- **Wire shape.** `SB … SE` followed by `WONT 70` is unusual. A client may answer `DONT 70`, which core ignores, so the exchange stays bounded. Crawlers that disconnect after the `SB` are unaffected. If a real client treats the `WONT` as "discard the data", revisit the rejected core callback in a shared #5 follow-up rather than in this plugin.
- **PLAYERS over-counts.** It counts open sockets, crawlers included, until a session or login subsystem exists. The provider behaviour is the seam for fixing that.
- **Global app env in tests.** S6–S8 mutate `:alchemy_mssp` env and so are `async: false`, restoring the env in `on_exit`. Everything else injects settings through handler opts and stays async.
- **Assumption A1 fails.** If the test-only `alchemy_telnet` dep does not compile into this app's test path, S9/S10 switch to a local `[0, 3, 6]` fixture in `test/support/fixtures.ex`. That keeps the change inside the new app.
- **Port contention (A2).** S12 binds `MUD_PORT`, and so do T6's S8, core's T3 S2 and any parallel sibling plugin that copies this pattern. The precheck makes contention fail loudly rather than flake. If parallel sibling merges make umbrella runs overlap, they need a shared serialising tag, which is a cross-plugin follow-up.
- **Parallel siblings.** Because no shared file is touched, the only expected merge surface is `mix.lock`, and only if Mix rewrites it. Any sibling that edits `config/config.exs` or the root `README.md` will not conflict with this task.

## Unresolved

- Whether the `alchemy` release should include `:alchemy_mssp`, and whether it should be enabled by default, are product decisions. Both are deliberately left out here, as T6 did.
- A root `README.md` section listing the #5 protocol plugins is deferred to a single docs pass after the parallel siblings merge, to avoid five-way README conflicts. Until then, this plugin's docs are in `apps/alchemy_mssp/README.md`.
