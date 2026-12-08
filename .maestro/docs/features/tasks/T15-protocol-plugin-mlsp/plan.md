# Plan: Protocol plugin: MLSP
**Status:** Approved
**Task:** T15 Protocol plugin: MLSP (#15)
**PRD:** GitHub issue #15@9c7103f

## Global constraints

Source of truth: `qa-plan.md`, approved at `74e6dab` (AC1–AC6, S1–S7). Every scenario is automated, and none is user-facing. There is no PRD, architecture or UX document. "MLSP" in the issue title is implemented as **MSLP, the Mud Server Link Protocol** (https://mudhalla.net/tintin/protocols/mslp/), per the user and the QA plan's scope. The app, module and plugin names keep the issue's spelling (`alchemy_mlsp`, `AlchemyMlsp`, `:mlsp`) so they match the issue and the QA plan; the moduledocs say it implements MSLP.

**No seed data, sign-off accounts, feature flags, setup command or `.maestro/signoff/*.local.json` are needed.** S7 needs only Postgres on `DB_PORT` (booting `:alchemy_core` starts `Alchemy.Repo`) and `MUD_PORT`, both from `.env.worktree`.

**Scope.** One new umbrella app, `apps/alchemy_mlsp`, holding:
1. `AlchemyMlsp.Manifest`, a T2 manifest with `registrations: []` and `requires: []`;
2. `AlchemyMlsp.Link`, a pure encoder from a link term to the exact MSLP bytes;
3. `AlchemyMlsp`, the public API: `encode/1`, `outbound/1`, `send/2` and `supported?/1`;
4. the failing-first tests for S1–S7 and their test support;
5. one README `### MSLP` subsection, after `### MTTS` and before `## Plugins`.

**Out of scope:**
- any change under `apps/alchemy_core/**`, `apps/alchemy_telnet/**` or `apps/alchemy_mtts/**`. Siblings T11 and T12 are editing core handler and connection files now; this plan touches none of them, including test support;
- any change to `config/**`, the root `mix.exs` or the releases. The plugin is **not** enabled by default, and `plugin_list_test.exs` keeps asserting `config :alchemy_runtime, :plugins, []`;
- any Telnet option. MLSP registers no `:protocol_handlers` entry and has no handler module, so it has no `decode/2`, `negotiate/2` or `encode/2`;
- inbound click decoding. A clicked MSLP link reaches the server as an ordinary typed line;
- the non-underlined `\e[4;24m` link start, secure links (`68;2`), jump marks (`68;4`) and jump links (`68;5`). The spec reserves secure links for the client, and the QA plan asks only for the underline link and the `SEND`, `PROMPT` and `MENU` labels;
- gating `send/2` on `supported?/1`. MSLP degrades to plain underlined text, so the send path never consults MTTS (QA risk "no capability gate");
- what a game session does with `supported?/1`;
- hex dependencies. None are added.

### Resolution: the `alchemy_mtts` dependency (AC1 versus S6/S7)

AC1 says `alchemy_mlsp` has no dependency on `alchemy_mtts`. S6 and S7 must boot `AlchemyMtts.Handler`. This plan resolves the tension with exactly one test-only, non-runtime dependency:

```elixir
deps: [
  {:alchemy_core, in_umbrella: true},
  {:alchemy_mtts, in_umbrella: true, only: :test, runtime: false}
]
```

- **Why `runtime: false` is required.** Mix's `compile.app` (Elixir `lib/mix/lib/mix/tasks/compile.app.ex`, lines 440–449) adds a dependency to the generated `:applications` when its `runtime` option is true (the default) and the current `Mix.env` is in its `:only` list. With `only: :test` alone, `_build/test/lib/alchemy_mlsp/ebin/alchemy_mlsp.app` would list `:alchemy_mtts`, and S1 would fail. With `runtime: false`, the dependency is still compiled in `:test` and its `ebin` is still on the code path, but it is left out of `:applications` and is never started with `alchemy_mlsp`.
- No `lib/` module references any `AlchemyMtts.*` module. `supported?/1` matches the frame's public shape by convention, not by calling `AlchemyMtts.Flags`.
- AC1 and S1 apply to the **runtime and compile closure**: the compiled `ebin/alchemy_mlsp.app` `:applications` closure, and the imports of every `.beam` in `alchemy_mlsp`'s `ebin`. Neither may reach `:alchemy_mtts` or an `AlchemyMtts.*` module. The test-only, non-runtime Mix dependency is allowed and is the only one.
- `alchemy_telnet` comes in transitively through `alchemy_mtts` in `:test` (it is a normal dependency of `alchemy_mtts`, so it is compiled and on the code path). S6 needs `AlchemyTelnet.Handler`, so no second test dependency is declared.
- The manifest's `requires` stays `[]`, so the loader never demands `:mtts` in `:plugins`.

**How S6 and S7 get MTTS without it being started.** Neither `alchemy_mtts` nor `alchemy_telnet` has a `mod:` (verified in their `mix.exs`), so there is no supervision tree to start; a handler is just a module the connection calls. What each test needs is the modules loadable and, where the plugin loader is involved, the application **loaded**:
- **S6** (in the test VM). `AlchemyMtts.Handler` and `AlchemyTelnet.Handler` load on first call from the code path. The test calls `PluginLoader.load([:alchemy_telnet, :alchemy_mtts, :alchemy_mlsp])`, which calls `Application.load/1` on each app (`plugin_loader.ex:235`), reading each `.app` from the code path. A `setup` asserts `Code.ensure_loaded?(AlchemyMtts.Handler)` and `Code.ensure_loaded?(AlchemyTelnet.Handler)`, so a missing code path fails with a clear message rather than inside the connection.
- **S7** (in a `:peer`). `AlchemyMlsp.TestPeer` starts the peer with the parent's `:code.get_path()`, which includes `alchemy_mtts`'s and `alchemy_telnet`'s `ebin` directories. It sets `:alchemy_runtime, :plugins` to `[:alchemy_mtts, :alchemy_mlsp]` and then runs `Application.ensure_all_started(:alchemy_core)`. Core's plugin startup calls `PluginLoader.load/1`, which `Application.load/1`s both apps and registers `:mtts` as a protocol handler; the listener resolves `protocol_handlers: [:mtts]` from that registry. Before connecting, S7 asserts `:peer.call(peer, Code, :ensure_loaded?, [AlchemyMtts.Handler]) == true`. Nothing calls `Application.start(:alchemy_mtts)`, and nothing needs to.

Rejected: no dependency at all, with S6/S7 faking the `{:mtts, result}` frame. S6 and S7 exist to prove coexistence with the real T9 handler and the real cycle; a fake proves nothing about T9's shape.

Rejected: a runtime dependency on `alchemy_mtts`. It breaks AC1 and forces MTTS onto every release that loads MLSP, against MSLP's graceful degradation.

### Verified project facts

Checked on this worktree at `74e6dab`. These describe the current code; they are not proposals.

- **T2 manifest accepts zero registrations.** `Alchemy.Plugin.Manifest` (`apps/alchemy_core/lib/alchemy/plugin/manifest.ex`) defaults `requires: []`, `registrations: []` and `children: []`. In `AlchemyCore.PluginLoader` (`apps/alchemy_core/lib/alchemy_core/plugin_loader.ex`), `valid_fields?/1` only requires `registrations` to be a proper list, and `validate_registrations/2` reduces over it, so `[]` returns `{:ok, manifest}`. `load/1` returns `%{ids, registrations, children}`, where `children` keeps one `%{id: id, specs: []}` entry per plugin even when its spec list is empty. The loader reads requirements from `Manifest.requires`, not from `.app` `:applications`.
- **Outbound text path.** `AlchemyCore.Connection.push/2` (`connection.ex:50–66`, `@impl Alchemy.Outbound`) is `GenServer.call(conn, {:push, message})`; it returns `:ok`, `{:error, :slow_client}` or, from its `catch :exit`, `{:error, :closed}`. `handle_call({:push, _})` runs `enqueue_messages/2` → private `encode/2` (`connection.ex:393–418`):
  - each handler's `encode/2` is offered the message first;
  - an unclaimed `{:text, iodata}` (or `{:prompt, iodata}`) is written as `AlchemyCore.Telnet.Encoder.escape/1`;
  - any other unclaimed term is dropped with a warning.
- **No current handler claims `{:text, _}`.** `AlchemyTelnet.Handler`, `AlchemyMtts.Handler`, `AlchemyNaws.Handler` and `AlchemyGmcp.Handler` (except its own `{:alchemy_gmcp, :send, _}`) return `:pass`; `AlchemyEor.Handler` claims only `{:prompt, _}`.
- **`Encoder.escape/1` keeps MSLP bytes intact.** It changes only bare `CR` (→ `CR NUL`), bare `LF` (→ `CR LF`) and `0xFF` (→ `IAC IAC`). `ESC` (`0x1B`), `BEL` (`0x07`), `[`, `]`, `;`, `{` and `}` pass through unchanged.
- **GMCP precedent.** `AlchemyGmcp.send/3` builds a term and calls `Connection.push/2`; `outbound/2` returns the same term for a session to return from `handle_frame/2`, because `push/2` from inside the connection process deadlocks (`apps/alchemy_gmcp/lib/alchemy_gmcp.ex`). GMCP needs its own term because only its handler can wrap `IAC SB 201 … IAC SE`. MSLP is plain in-band text, so it needs no handler.
- **Session messages.** `handle_frames/2` (`connection.ex:360–380`) passes each `handle_frame/2` message list to `enqueue_messages/2`, the same path as `push/2`.
- **T9 frame shape.** `AlchemyMtts.Handler` emits exactly one `{:mtts, result}` session frame per completed cycle, where `result` is the plain map `%{client_name, terminal_type, flags, bitvector, raw}`. `flags` and `bitvector` come from `AlchemyMtts.Flags.parse/1` on the third `IS` payload; when it is missing or unparseable, `flags` is `%{}` and `bitvector` is `nil` (the `WONT`, timeout, quiet and idle closes). `AlchemyMtts.Flags.decode/1` always returns all twelve keys, booleans only, and bit `1024` is `:mslp`. `parse("MTTS 1037")` gives `{:ok, %{bitvector: 1037, flags: decode(1037)}}` with `mslp: true`.
- **T9 wire.** The handler sends `IAC DO 24` from `init/1`; `IAC WILL 24` draws `IAC SB 24 1 IAC SE`; each `IAC SB 24 0 <payload> IAC SE` draws another `SEND` until a repeated payload (or the 4th `SEND`) closes the cycle. Its plugin id and handler key are both `:mtts`.
- **T6.** `AlchemyTelnet.Handler.options/0` is `[0, 3, 6]`; its manifest key is `:telnet_baseline`.
- **Test support available through `in_umbrella`.** `AlchemyCore.TestPipeline` (`apps/alchemy_core/test/support/pipeline_cases.ex`): `open(:test_transport, overrides)`, `send_bytes/2`, `recv/2`, `conn_pid/1`, `await_closed/2`, with defaults `max_frame_bytes: 1_024`, `:truncate`, `idle_timeout_ms: 10_000`, `negotiation_timeout_ms: 5_000`. `AlchemyCore.TestSession` sends `{:session_frame, conn, frame}`. `AlchemyCore.TestProtocol.Line` decodes lines to `{:test_line, l}`.
- **Live-boot precedent.** `AlchemyMtts.TestPeer.with_live_peer(plugins, overrides, callback)` and `AlchemyGmcp.LiveEcho` (a session that registers its connection under its module name). In `:test` the listener binds port 0, and `:alchemy_core, :mud_port` comes from `MUD_PORT` in `.env.worktree`.
- **Mix `.app` generation.** Elixir's `compile.app` (`lib/mix/lib/mix/tasks/compile.app.ex`, `apps_from_runtime_prod_deps/2` and `runtime_app?/1`, lines 440–449 per review; same logic in the installed 1.20.4 source) lists a dependency in `:applications` when `runtime` is true (the default), `app` is true, and `Mix.env` is in its `:only`. So `only: :test` alone is listed in the test `.app`; adding `runtime: false` leaves it out.
- **No `mod:` in the MTTS stack.** `apps/alchemy_mtts/mix.exs` and `apps/alchemy_telnet/mix.exs` declare no `mod:`, so loading the application and its modules is all a handler needs. `PluginLoader` calls `Application.load/1` for each configured app (`plugin_loader.ex:235`), and `AlchemyMtts.TestPeer` starts its peer with the parent's `:code.get_path()`.
- **Dependency checks.** `apps/alchemy_core/test/dependency_graph_test.exs` forbids only `:alchemy_web`, `:alchemy_runtime`, `:phoenix` and `alchemy_protocol_*`, so S1 checks the core closure itself, as T7 and T9 did.
- **README.** `## Telnet socket server` → … `### GMCP` (line 301) → `### MTTS` (line 346) → `## Plugins` (line 422).

### Assumptions to verify

- **A1 (Task 1).** With `{:alchemy_mtts, in_umbrella: true, only: :test, runtime: false}`, the generated `_build/test/lib/alchemy_mlsp/ebin/alchemy_mlsp.app` lists `:alchemy_core` (plus `:kernel`, `:stdlib`, `:elixir`, `:logger`) and **not** `:alchemy_mtts` or `:alchemy_telnet`, while `Code.ensure_loaded?(AlchemyMtts.Handler)` is `true` in the test VM. This follows from `runtime_app?/1` in Elixir 1.20's `compile.app.ex` (checked in the installed 1.20.4 source: `Keyword.get(opts, :runtime, true) and … matching_only?(opts)`). Verify both after `MIX_ENV=test mix compile` and record the `.app` `:applications` list in the task note. If either fails, stop and report to the controller instead of weakening S1.
- **A2 (Task 1).** The scaffold compiles under `MIX_ENV=test mix compile --warnings-as-errors` with no `lib/` modules. Tests reach `AlchemyMlsp`, `AlchemyMlsp.Link` and `AlchemyMlsp.Manifest` only through module attributes built with `Module.concat/1` and `apply/3`, as T7 and T9 did.
- **A3 (Task 1).** Test support uses only the `AlchemyMlsp.` prefix. Test support is copied, not shared: `AlchemyMtts.TestPeer` and `AlchemyMtts.Wire` belong to T9's tests and may change, so `AlchemyMlsp.TestPeer` and `AlchemyMlsp.Wire` are local copies.
- **A4 (Task 4).** Umbrella `mix test` runs one app at a time, so S7 never binds `MUD_PORT` with another app's live-boot test. S7 prechecks the port and fails clearly if it is taken.

### Decision: output path — `Connection.push(conn, {:text, bytes})`

`AlchemyMlsp.send/2` encodes the link and calls `AlchemyCore.Connection.push(conn, {:text, bytes})`. `AlchemyMlsp.outbound/1` returns `{:ok, {:text, bytes}}` for a session to return from `handle_frame/2`, where `push/2` would deadlock. Both reach `enqueue_messages/2`, where no current handler claims `{:text, _}` and `Encoder.escape/1` writes the bytes unchanged (MSLP bytes contain no `CR`, `LF` or `0xFF` after validation, except `0xFF` inside caller text, which is correctly doubled for Telnet). The bytes then go through the bounded output queue and any output transform (for example MCCP), exactly like every other line of game text.

Rejected: a plugin term such as `{:alchemy_mlsp, :send, bytes}` with its own handler `encode/2`, as GMCP does. It needs a `:protocol_handlers` registration, which would claim a handler slot for no option and contradict `registrations: []` (AC1, AC5).

Rejected: `{:prompt, bytes}`. `AlchemyEor.Handler` claims prompts and appends `IAC EOR`; a link is not a prompt.

Rejected: writing to the transport or socket directly. AC2 forbids it, and it would bypass the queue, its slow-client bound and output transforms.

### Decision: the frozen public API

```elixir
@type link ::
        {:link, text :: binary()}
        | {:send, text :: binary(), command :: binary()}
        | {:prompt, text :: binary(), command :: binary()}
        | {:menu, text :: binary(), [{name :: binary(), command :: binary()}, ...]}

AlchemyMlsp.encode(link) :: {:ok, binary()} | {:error, :invalid}
AlchemyMlsp.outbound(link) :: {:ok, {:text, binary()}} | {:error, :invalid}
AlchemyMlsp.send(GenServer.server(), link) ::
  :ok | {:error, :invalid | :slow_client | :closed}
AlchemyMlsp.supported?(term()) :: boolean()
```

- `encode/1` delegates to `AlchemyMlsp.Link.encode/1`, which holds the byte rules. Both are pure and never raise.
- `send/2` is `with {:ok, term} <- outbound(link), do: Connection.push(conn, term)`. On `{:error, :invalid}` it returns before `push/2`, so nothing is queued (AC3). It never reads MTTS state or option 24 (AC2).
- The moduledoc of `AlchemyMlsp` warns not to call `send/2` from `Alchemy.Session.handle_frame/2`, as `AlchemyGmcp` does.

Rejected: GMCP-style `send(conn, label, text, arg)` with string labels. The tagged tuple makes "unknown label" a single match failure and keeps `MENU`'s pair list typed.

### Decision: exact bytes (MSLP spec, "Simple Links", "Complex Links", "MENU")

`ESC` is `\e` (`0x1B`) and `BEL` is `\a` (`0x07`). `T` is the display text, `C` the command.

| Link | Bytes |
|---|---|
| `{:link, T}` | `"\e[4m" <> T <> "\e[24m"` |
| `{:send, T, C}` | `"\e]68;1;SEND;" <> C <> "\a" <> "\e[4m" <> T <> "\e[24m"` |
| `{:prompt, T, C}` | `"\e]68;1;PROMPT;" <> C <> "\a" <> "\e[4m" <> T <> "\e[24m"` |
| `{:menu, T, [{n1, c1}, {n2, c2}]}` | `"\e]68;1;MENU;{" <> n1 <> "}{" <> c1 <> "}{" <> n2 <> "}{" <> c2 <> "}\a" <> "\e[4m" <> T <> "\e[24m"` |

These follow the spec's examples byte for byte, for instance `\e]68;1;SEND;say Hello World!\a\e[4m(click me)\e[24m` and `\e]68;1;MENU;{a tasty donut}{buy donut}{a loaf of bread}{buy bread}\a\e[4mshopping list\e[24m`. The simple link uses exactly `\e[4m` and `\e[24m`, which the spec requires ("These exact codes must be used"). Menu pairs are joined with no separator, in list order; the spec permits but does not require spaces between pairs. Labels are upper case, as the spec says labels are case sensitive.

Rejected: emitting `\e]68;1;;\a` before a simple link. The spec defines the simple link as the bare underline pair.

### Decision: validation (AC3)

`encode/1` returns `{:error, :invalid}` for every term that is not one of the four `link` shapes, including `{:secure, _, _}`, `{:jump, _, _}`, `{"SEND", _, _}`, `{:SEND, _, _}`, `{:send, t}` and `nil`. For a recognised shape:
- `T`, `C`, each menu name and each menu command must be a **non-empty binary**;
- none of them may contain `NUL` (`0x00`), `BEL` (`0x07`), `ESC` (`0x1B`), `CR` (`0x0D`) or `LF` (`0x0A`);
- each menu name and menu command may not contain `{` or `}`;
- the menu list must be a non-empty proper list of 2-tuples.

`NUL`, `BEL` and the braces come from AC3 and the spec ("Including curly braces … is not allowed", "The `\a` and `\0` sequence cannot be used"). `ESC`, `CR` and `LF` are this plan's additions: `ESC` would let caller text end the underline or open another escape sequence early, and `Encoder.escape/1` rewrites `CR`/`LF` into the middle of the OSC, which breaks the exact bytes. S4 tests every AC3 case, plus `ESC`, `LF`, `CR` and empty-binary cases for these additions.

Not validated: UTF-8 (MUD text may be Latin-1, matching T9's raw handling) and `;` in a command (the command is the OSC's last argument and runs to `BEL`).

Rejected: rejecting only AC3's bytes. A `CR` or `LF` would pass validation and then reach the wire as different bytes from those `encode/1` returned.

### Decision: `supported?/1` over T9's frame (AC4)

```elixir
def supported?({:mtts, %{flags: %{mslp: true}}}), do: true
def supported?(%{flags: %{mslp: true}}), do: true
def supported?(_), do: false
```

Exactly two shapes return `true`: the `{:mtts, result}` 2-tuple and the bare `result` map, each with `flags` a map whose `:mslp` value is the boolean `true`. There is no recursion, so `{:mtts, {:mtts, result}}` is `false`. It reads no `AlchemyMtts` module, has no guard that can raise, and returns `false` for `flags: %{}`, `mslp: false`, a truthy non-boolean such as `1` or `"true"`, a keyword-list `flags`, a missing `flags`, `nil`, `{:gmcp, …}`, and 3-tuples.

### Decision: manifest

```elixir
%Alchemy.Plugin.Manifest{
  id: :mlsp,
  version: "0.1.0",
  contract_version: Alchemy.Plugin.contract_version(),
  registrations: []
}
```

`requires` and `children` stay at their `[]` defaults. `AlchemyMlsp.Manifest` declares `@behaviour Alchemy.Plugin`. `mix.exs` sets `env: [plugin_manifest: AlchemyMlsp.Manifest]` and has no `mod:`.

Rejected: a placeholder `:protocol_handlers` entry. It would claim a handler slot and imply option ownership (QA scope).

### Decision: the S7 live boot

`AlchemyMlsp.TestPeer.with_live_peer(plugins, overrides, callback)` is a copy of `AlchemyMtts.TestPeer` (A3). S7 passes plugins `[:alchemy_mtts, :alchemy_mlsp]` and `[{:alchemy_core, AlchemyCore.TcpListener, [port: mud_port, connection: [protocol_handlers: [:mtts], session: AlchemyMlsp.LiveSession]]}]`.

`AlchemyMlsp.LiveSession` (`test/support/live_session.ex`) registers its connection under its own module name in `init/2`, as `AlchemyGmcp.LiveEcho` does. On `{:mtts, result}` it unwraps the outbound term first, as `AlchemyGmcp.LiveEcho` does (`live_echo.ex:14–16`): `{:ok, link_term} = apply(@mlsp, :outbound, [{:send, "(click me)", "say Hello World!"}])`, then returns `{:ok, state, [{:text, "MSLP #{apply(@mlsp, :supported?, [{:mtts, result}])}\n"}, link_term]}`, where `link_term` is the bare `{:text, bytes}`. The `{:ok, _}` wrapper must never reach the message list, because `Connection.encode/2` (`connection.ex:409–417`) drops any unclaimed term other than `{:text, _}` and `{:prompt, _}`. Every other frame returns `{:ok, state, []}`. This makes the session's own call to `supported?/1` observable on the socket.

`mud_port` is `Application.fetch_env!(:alchemy_core, :mud_port)`, and the test asserts it equals `String.to_integer(System.fetch_env!("MUD_PORT"))`. No port number appears in any file.

Rejected: enabling the plugins in `config.exs`. It breaks `plugin_list_test.exs` and turns protocol plugins on by default.

### Invariants

- Nothing under `apps/alchemy_core/**`, `apps/alchemy_telnet/**`, `apps/alchemy_mtts/**`, `config/**`, the root `mix.exs` or the releases changes. `mix.lock` changes only if Mix rewrites it.
- `alchemy_mlsp` has exactly two Mix deps: `{:alchemy_core, in_umbrella: true}` and `{:alchemy_mtts, in_umbrella: true, only: :test, runtime: false}`.
- No `lib/` module of `alchemy_mlsp` references an `AlchemyMtts.*` module. Its `.app` closure never reaches `:alchemy_mtts`, and `alchemy_core`'s never reaches `:alchemy_mlsp`.
- The manifest registers nothing and requires nothing. No `:protocol_handlers` entry is owned by `:mlsp`.
- `send/2` goes only through `Connection.push/2`; on invalid input it never calls it.
- `encode/1`, `outbound/1` and `supported?/1` are pure and never raise.
- No hard-coded port. S7 reads `MUD_PORT`; everything else uses the test transport.

### Commands and setup

From the umbrella root:
1. `bin/setup`.
2. `set -a; . ./.env.worktree; set +a; mix test`.
3. `MIX_ENV=test mix compile --warnings-as-errors`.
4. `mix format --check-formatted`.

## Waves

The plan runs in four waves:
1. Task 1 scaffolds `apps/alchemy_mlsp` and writes failing tests for S1–S7.
2. Task 2 implements `AlchemyMlsp.Link` and Task 3 implements `AlchemyMlsp.Manifest`. They are independent and file-disjoint (`link.ex` versus `manifest.ex`).
3. Task 4 implements the public `AlchemyMlsp` module. It needs `Link` from Task 2 and the manifest from Task 3 for S6 and S7.
4. Task 5 adds the README "MSLP" subsection.

### Task 1. Scaffold `apps/alchemy_mlsp` and write failing tests for S1–S7
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_mlsp/mix.exs, apps/alchemy_mlsp/.formatter.exs, apps/alchemy_mlsp/test/test_helper.exs, apps/alchemy_mlsp/test/support/test_peer.ex, apps/alchemy_mlsp/test/support/mlsp_wire.ex, apps/alchemy_mlsp/test/support/live_session.ex, apps/alchemy_mlsp/test/mlsp_registration_test.exs, apps/alchemy_mlsp/test/mlsp_send_test.exs, apps/alchemy_mlsp/test/mlsp_support_test.exs, apps/alchemy_mlsp/test/mlsp_coexistence_test.exs, apps/alchemy_mlsp/test/mlsp_live_boot_test.exs, mix.lock
**Covers:** S1, S2, S3, S4, S5, S6, S7

**Skeleton.** `mix.exs` is a copy of `apps/alchemy_mtts/mix.exs` with `app: :alchemy_mlsp`, `env: [plugin_manifest: AlchemyMlsp.Manifest]` and the two deps from "Resolution: the `alchemy_mtts` dependency". `.formatter.exs` and `test/test_helper.exs` match `alchemy_mtts`'s. Add **no** `lib/` modules (A2). Verify A1 and record the result in the task note.

**Support.**
- `AlchemyMlsp.Wire` (`mlsp_wire.ex`): `do24/0`, `will24/0`, `wont24/0`, `send24/0` (`<<255, 250, 24, 1, 255, 240>>`), `is(payload)` with `0xFF` doubled, and `link_bytes/1`, which builds the expected bytes from the table in "Decision: exact bytes" **independently** of `lib/`.
- `AlchemyMlsp.TestPeer` and `AlchemyMlsp.LiveSession`, as in "Decision: the S7 live boot".

Use `AlchemyCore.TestPipeline.open(:test_transport, …)` with `session: {AlchemyCore.TestSession, notify: self()}` unless stated.

| Id | File | Assertions |
|---|---|---|
| S1 | `mlsp_registration_test.exs` | `AlchemyMlsp.Manifest.manifest()` is an `%Alchemy.Plugin.Manifest{}` with `id: :mlsp`, a binary `version`, `contract_version == Alchemy.Plugin.contract_version()`, `requires == []`, `registrations == []`, `children == []`. `PluginLoader.load([:alchemy_mlsp])` returns `{:ok, %{ids: [:mlsp], registrations: [], children: [%{id: :mlsp, specs: []}]}}`. Walk the transitive `:applications` closure of `ebin/alchemy_core.app` (as T9's S1 does): `:alchemy_mlsp` absent. Walk the closure of `ebin/alchemy_mlsp.app`: `:alchemy_mtts` absent. For every `.beam` in `Application.app_dir(:alchemy_mlsp, "ebin")`, `:beam_lib.chunks(path, [:imports])` contains no module whose name starts with `Elixir.AlchemyMtts`. |
| S2 | `mlsp_send_test.exs` | `describe "Link.encode"` (reaches only `AlchemyMlsp.Link`): `Link.encode/1` returns `{:ok, link_bytes(l)}` for `{:link, "look"}`, `{:send, "(click me)", "say Hello World!"}` and `{:prompt, "(edit)", "tell bob "}`. `describe "public API"`: `AlchemyMlsp.encode/1` returns the same results. `describe "send"`: (a) handlers `[]` (no MTTS configured): `AlchemyMlsp.send(conn, l)` returns `:ok` for each link, and `recv` yields exactly `link_bytes(l)` in order. (b) handlers `[AlchemyMtts.Handler]`, after receiving `do24()` and sending nothing else (no cycle run): the same three sends yield the same bytes. `outbound(l) == {:ok, {:text, link_bytes(l)}}`. |
| S3 | `mlsp_send_test.exs` | `{:menu, "shopping list", [{"a tasty donut", "buy donut"}, {"a loaf of bread", "buy bread"}, {"a big tomato", "buy tomato"}]}` encodes to exactly `"\e]68;1;MENU;{a tasty donut}{buy donut}{a loaf of bread}{buy bread}{a big tomato}{buy tomato}\a\e[4mshopping list\e[24m"` (a literal, not `link_bytes/1`). `describe "Link.encode"` asserts this through `Link.encode/1`; `describe "public API"` asserts it through `AlchemyMlsp.encode/1`, and `describe "send"` asserts `send/2` queues exactly those bytes under both handler sets from S2. |
| S4 | `mlsp_send_test.exs` | One shared case list. `describe "Link.encode"` asserts `{:error, :invalid}` from `Link.encode/1` for every case. `describe "public API"` asserts it from `AlchemyMlsp.encode/1` and `outbound/1`. `describe "send"` asserts it from `send/2` for every case, then sends one valid link and receives only its bytes (nothing was queued). Cases: unknown labels `{:secure, "t", "c"}`, `{"SEND", "t", "c"}`, `{:SEND, "t", "c"}`; wrong shapes `{:send, "t"}` and `nil`; `{:menu, "t", []}`; a menu name and, separately, a menu command containing each of `{`, `}`, `<<7>>`, `<<0>>`; text and command containing `<<7>>` or `<<0>>` for `:link`, `:send` and `:prompt`; the plan's extra bytes in text and in a command: `ESC` (`<<27>>`), `LF` (`<<10>>`) and `CR` (`<<13>>`); and empty binaries: `{:link, ""}`, `{:send, "", "c"}`, `{:send, "t", ""}`, `{:prompt, "t", ""}`, `{:menu, "", [{"n", "c"}]}`, `{:menu, "t", [{"", "c"}]}` and `{:menu, "t", [{"n", ""}]}`. |
| S5 | `mlsp_support_test.exs` | Pure, `async: true`, no connection. Fixtures are literal maps written to match `AlchemyMtts.Flags.decode/1` (all twelve keys). `true` only for `{:mtts, r}` and bare `r` where `r` is `%{client_name: "Mudlet", terminal_type: "xterm", bitvector: 1037, raw: [...], flags: f}` and `f` is the literal twelve-key map equal to `decode(1037)` (`ansi`, `utf8`, `colors_256` and `mslp` true). `false` for: bitvector 13, the literal map equal to `decode(13)` (`ansi`, `utf8` and `colors_256` true, `mslp` false); `flags: %{}, bitvector: nil`; `nil`; `{:gmcp, r}`; `{:mtts, r, :extra}`; `{:mtts, {:mtts, r}}`; `%{}`; `%{mslp: true}`; `%{flags: nil}`; `%{flags: [mslp: true]}`; `%{flags: %{mslp: 1}}`; `"MTTS 1024"`. No case raises. |
| S6 | `mlsp_coexistence_test.exs` | `setup` asserts `Code.ensure_loaded?(AlchemyMtts.Handler)` and `Code.ensure_loaded?(AlchemyTelnet.Handler)` (see "How S6 and S7 get MTTS"). `PluginLoader.load([:alchemy_telnet, :alchemy_mtts, :alchemy_mlsp])` returns ids including `:mlsp`, and its `:protocol_handlers` registrations are exactly `:telnet_baseline` and `:mtts`, none owned by `:mlsp`. Build handlers from those registrations' modules (`[AlchemyTelnet.Handler, AlchemyMtts.Handler]`) and open a connection. Assert the T9 cycle: `do24()`; `will24()` → `send24()`; `is("Mudlet")`, `is("xterm")`, `is("MTTS 1037")` each → `send24()`; repeat → one `{:mtts, %{bitvector: 1037}}` frame. Assert T6's options: `IAC DO 0` → exactly `IAC WILL 0` and `options[0].local == :yes`; `IAC DO 6` → exactly `IAC WILL 6 IAC WONT 6`. Representative T3 regressions with the same handlers: `"lo"` then `"ok\r\n"` in two writes → one `{:line, "look"}`; a 4 KiB SB on unowned option 99 under `:truncate` leaves the connection alive and a following line round-trips; `IAC DO 99` sent twice and `IAC WILL 99` sent twice each draw the refusal bytes current core gives, captured against current core in this task as a characterisation (green before and after). Midway, `AlchemyMlsp.send(conn, {:send, "x", "y"})` puts exactly its bytes on the wire and does not disturb the cycle. |
| S7 | `mlsp_live_boot_test.exs` | `async: false`, `@moduletag :live_boot`. Read and assert `mud_port`, precheck it by binding and releasing it. Run `with_live_peer` per "Decision: the S7 live boot" and assert `{:ok, _}`, then assert `:peer.call(peer, Code, :ensure_loaded?, [AlchemyMtts.Handler])` is `true`. Over `:gen_tcp`: `do24()` ← ; `will24()` → `send24()` ; `is("Mudlet")` → `send24()` ; `is("xterm")` → `send24()` ; `is("MTTS 1037")` → `send24()` ; `is("MTTS 1037")` → exactly `"MSLP true\r\n" <> link_bytes({:send, "(click me)", "say Hello World!"})`. Then `:peer.call(peer, AlchemyMlsp, :send, [AlchemyMlsp.LiveSession, menu])` returns `:ok`, and the S3 menu bytes arrive on the same socket. |

Finish with `MIX_ENV=test mix compile --warnings-as-errors` passing and every new test failing for the missing `lib/` modules, not for a typo. Commit `mix.lock` only if Mix changed it.

### Task 2. Implement the MSLP link encoder
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_mlsp/lib/alchemy_mlsp/link.ex
**Covers:** S2, S3, S4

Implement `AlchemyMlsp.Link.encode/1` per "Decision: exact bytes" and "Decision: validation". It is pure, matches the four shapes, validates every field, and never raises on any term. The `@moduledoc` gives the byte table, links the MSLP spec and lists the rejected bytes and why `ESC`, `CR` and `LF` are rejected. Gate: `mix test apps/alchemy_mlsp/test/mlsp_send_test.exs --only describe:"Link.encode"` green. Those blocks reach only `AlchemyMlsp.Link`, so they pass without the public module; the `"public API"` and `"send"` blocks stay red until Task 4. Do not edit tests.

### Task 3. Implement the MLSP manifest
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_mlsp/lib/alchemy_mlsp/manifest.ex
**Covers:** S1

Implement `AlchemyMlsp.Manifest` per "Decision: manifest". The `@moduledoc` says the plugin implements MSLP, registers nothing, owns no Telnet option and requires no plugin. Gate: `mlsp_registration_test.exs` green. Do not edit tests.

### Task 4. Implement the public `AlchemyMlsp` API
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2, 3
**Files:** apps/alchemy_mlsp/lib/alchemy_mlsp.ex
**Covers:** S2, S3, S4, S5, S6, S7

Implement `encode/1`, `outbound/1`, `send/2` and `supported?/1` per "Decision: the frozen public API", "Decision: output path" and "Decision: `supported?/1`". `send/2` calls only `AlchemyCore.Connection.push/2` and returns before it on invalid input. Reference no `AlchemyMtts` module. The `@moduledoc` states that MSLP needs no capability check before sending, documents the `{:mtts, result}` shape `supported?/1` reads, and warns against `send/2` inside `handle_frame/2`.

Change nothing outside this file and do not edit tests. Gate: full `mix test` green (S1–S7 and every existing test), `--warnings-as-errors` and format. A failing S6 or S7 is an implementation bug, not a reason to loosen the test.

### Task 5. Document the MSLP plugin
**Role:** tech-writer
**Tier:** pool
**Wave:** 4
**Depends on:** 2, 3, 4
**Files:** README.md
**Covers:** S2, S3, S5

Add one `### MSLP` subsection under `## Telnet socket server`, after `### MTTS` and before `## Plugins`. Add **only** that block and edit no surrounding text, because sibling tasks add their own subsections in parallel. Cover:
- the `apps/alchemy_mlsp` app, plugin id `:mlsp`, that it implements MSLP (the issue's "MLSP"), that it registers nothing and owns no option;
- enabling it: add `:alchemy_mlsp` to `config :alchemy_runtime, :plugins`. It is off by default and needs nothing in `protocol_handlers`;
- the four link shapes with their exact bytes, and the validation rules;
- `send/2` versus `outbound/1` inside `handle_frame/2`;
- `supported?/1` over the MTTS frame, and that sending is never gated on it.

Do not touch code or tests.

## Risks

- **Name.** The plan rests on "MLSP" meaning MSLP, as the user confirmed. If that changes, every task is void.
- **T9 shape drift.** `supported?/1` reads `flags.mslp` by convention. A change to T9's frame is caught only by S5's literal fixtures and S6/S7's real cycle, not at compile time.
- **A1 / `runtime: false`.** Dropping `runtime: false` from the `alchemy_mtts` dependency puts `:alchemy_mtts` into the test `.app` and fails S1. Task 1 verifies the `.app` contents before any code is written and escalates instead of loosening S1.
- **A future handler claiming `{:text, _}`.** A later plugin whose `encode/2` claims or rewrites `{:text, _}` would alter MSLP bytes. Today none does; S6 and S7 catch it for the T6/T9 stack.
- **Command semicolons.** Commands may contain `;`. The spec treats the second OSC argument as running to `BEL`, but a client that splits on every `;` would truncate. Callers needing certainty should avoid `;`.
- **Sibling merges.** No shared file is edited. Only `README.md` can conflict, and only at the subsection boundary.
- **Port contention (A4).** S7 binds `MUD_PORT`; its precheck makes contention fail loudly rather than flake.

## Unresolved

- Whether the non-underlined `\e[4;24m` start, jump marks and jump links should be added later. They are out of scope here.
- Whether the `alchemy` release should include `:alchemy_mlsp` and enable it by default. That is a product decision, deliberately left out.
