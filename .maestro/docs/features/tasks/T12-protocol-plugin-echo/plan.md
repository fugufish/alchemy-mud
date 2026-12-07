# Plan: Protocol plugin: ECHO
**Status:** Draft
**Task:** T12 Protocol plugin: ECHO (#12)
**PRD:** GitHub issue #12@b44981a
**QA:** qa-plan.md@ab35495 (AC1–AC6, S1–S12)
**User-visible:** no — this is protocol negotiation and a developer API; all QA scenarios are automated.

## Global constraints

Source of truth is the approved QA plan at `ab35495`, the issue #12 reference it records, this task brief, and the existing T2/T3/T6 contracts. The GitHub issue body was unavailable from this worktree when planning; its content is represented by the approved QA plan. There is no UX document in this task folder. This plan changes documentation only; implementation tasks below describe later work.

**Verified project facts.** `AlchemyCore.Connection` currently handles only `:push` and `:info` calls. It serializes parsing, negotiation, handler state and output queue writes in one process. `AlchemyCore.Connection.Negotiation` maps each option to the first handler listing it, calls that owner for inbound negotiation, emits handler output, and applies any output transform. Its core state has `:no`, `:requested`, `:wantyes`, and `:yes`, but no `:wantno`: outbound `WONT`/`DONT` settles core immediately, and core drops a confirming negative verb from `:no`. `options/1` lists only options that have been touched. `AlchemyTelnet.QMethod` already implements RFC 1143 with `:wantno` and an opposite-request queue, and its moduledoc describes how sibling handlers settle `:wantno` under core. The existing `AlchemyTelnet.Handler` owns only `[0, 3, 6]` and has a no-op catch-all. `AlchemyCore.TestPipeline`, the T6 live-peer support, and `MUD_PORT` handling exist.

**Architectural assumptions to test in Task 1.** A new umbrella app can depend on `:alchemy_telnet` without adding a dependency back from `:alchemy_core`; test support from `alchemy_core` remains visible to the new app's test compiler; a `Negotiation.request/4` helper can reuse the current private owner-call and transform gate without changing inbound behavior. If any fails, keep the ownership and transform semantics and report the smallest needed adjustment before changing the frozen T3 path.

**Scope and boundaries.** Add `apps/alchemy_echo` as a T2 plugin, with option 1 as its sole ownership. Add only the generic `AlchemyCore.Connection.request_option/3` entry point and the strictly necessary `AlchemyCore.Connection.Negotiation` helper; cover both with core tests. Do not edit `apps/alchemy_telnet`, parser, encoder, plugin loader, runtime defaults, releases, or existing core/telnet tests. Do not add migrations or persistent ECHO state. T10 NAWS, T16 EOR and T9 MTTS are parallel siblings: keep the core patch small and additive, and resolve concurrent edits in `connection.ex` without replacing their work. Add only an ECHO subsection to the root README.

### Package and interfaces

**App.** `apps/alchemy_echo/mix.exs` follows the T6 plugin shape: `app: :alchemy_echo`, `elixirc_paths(:test) == ["lib", "test/support"]`, `env: [plugin_manifest: AlchemyEcho.Manifest]`, and in-umbrella dependencies on `:alchemy_core` and `:alchemy_telnet`. No application process or root Mix edit is needed.

**Manifest.** `AlchemyEcho.Manifest.manifest/0` returns `%Alchemy.Plugin.Manifest{id: :echo, version: "0.1.0", contract_version: Alchemy.Plugin.contract_version(), registrations: [...]}` with exactly one `%Alchemy.Plugin.Registration{type: :protocol_handlers, key: :echo, owner: :echo, module: AlchemyEcho.Handler, contract_version: Alchemy.Plugin.contract_version(), metadata: []}`. `AlchemyEcho.Handler.options/0` returns `[1]`.

**Public calls.** `AlchemyEcho.suppress(conn)` calls `AlchemyCore.Connection.request_option(conn, :will, 1)`; `AlchemyEcho.restore(conn)` calls `request_option(conn, :wont, 1)`. Both return the core result unchanged. They operate on one connection pid, never global state. Suppression means asking the client to stop local echo; the plugin does not echo characters itself.

**Generic core API.** `AlchemyCore.Connection.request_option(conn, verb, option)` accepts `verb` in `[:will, :wont, :do, :dont]` and `option` in `0..255`, for sibling plugins as well as ECHO. The public function validates arguments and makes a synchronous `GenServer.call`. The connection looks up the option's first registered owner using the existing `Negotiation.owners` map and delivers `{:request, verb, option}` to that owner's `negotiate/2`, preserving its state. It does not broadcast a command to unowned handlers or inject a raw Telnet byte. A small `Negotiation.request/4` helper reuses the existing owner-call, `emit/2`, and transform gate so the handler's returned negotiation outputs update core state, arm/cancel timers, and become ordered `{:send, ...}`/`{:transform, ...}` ops. `Connection.apply_ops/2` queues those ops exactly as for inbound and timeout events. `:ok` means the owner was called and its ops applied, including a Q-method no-op; it does not claim peer agreement. Invalid verb/option returns `{:error, :invalid_request}` without calling a handler. An unowned option returns `{:error, :unowned_option}` with no state or wire change. An output-queue overflow returns `{:error, :slow_client}` and closes the connection as `push/2` does; a gone or closing connection returns `{:error, :closed}`. Existing inbound, init, timeout and `info/1` behavior stays unchanged. The synthetic request is an additive private event to the existing callback, documented on this API; no T3 callback signature or inbound contract is replaced.

**Handler.** `AlchemyEcho.Handler.init/1` keeps `%{q: AlchemyTelnet.QMethod.new(), notify: pid | nil, accept_do?: boolean | (option -> boolean)}`. Default `offer: []` sends nothing. Optional `offer: [{:will, 1}]` calls `QMethod.request(q, :us, 1, :enable)` and returns its output; invalid offers fail clearly. `accept_do?` defaults to `false` for unsolicited `DO 1`; an outstanding server offer is confirmed by Q-method without consulting that policy. `WILL 1` is always refused with `DONT 1` by passing `false` to Q-method for the `:him` side. `negotiate/2` sends `{:request, :will, 1}` and `{:request, :wont, 1}` through `QMethod.request/4`; other request verbs for option 1 can be rejected with no output, since ECHO owns only the local side. Inbound `DO`/`DONT`/`WILL`/`WONT` uses `QMethod.inbound/3`; timeout uses `QMethod.timeout/3`. When `QMethod.request(:disable)` or an inbound transition produces `:wantno`, feed the expected negative confirmation to `QMethod.inbound/3` in that same callback, as T6's helper documentation prescribes. Preserve any outputs from both steps in order. This reconciles helper and core at `:no` after a self-initiated `WONT`, despite core's lack of `:wantno` and its suppression of later `DONT`. Do not add an `already_requested` flag or duplicate RFC 1143 logic. `decode/2` returns `{:pass, state}` and `encode/2` returns `:pass`. Notify only option-1 events with `{:alchemy_echo, :negotiated, event, QMethod.state(q, side, 1)}` for agreement tests; no notification for other options.

**Invariants.** Only the first registered owner of option 1 can change it. Repeated `suppress/1` or `restore/1` in a settled or matching outstanding state emits no duplicate verb. An unsolicited positive request is refused once per inbound event; a peer confirmation produces no reply. At every settled point, Q-method `:us` and `Connection.info(conn).options[1].local` agree. A fresh untouched option has no `options[1]` entry, which means the default `:no` on both sides under the existing lazy map; after any request, option 1 is present. No ECHO handler output changes line delivery or negotiates 0, 3 or 6.

**Commands.** Export `.env.worktree` when needed (`set -a; . ./.env.worktree; set +a`) and run `mix test` from the umbrella root. Also run `MIX_ENV=test mix compile --warnings-as-errors` and `mix format --check-formatted`. S11 must read `MUD_PORT` from the environment populated by `.env.worktree`; it must never hard-code or default a port. Its real peer should use a separate Erlang node as in T6, configure both plugins, and close sockets and node in `after`.

## Waves

Wave 1 is Task 1 alone: write all failing S1–S12 scenarios and focused core API tests before production modules. Wave 2 has the generic core API and ECHO plugin in separate files, with Task 3 depending on Task 2 because it exercises that API. Wave 3 documents the finished behavior. Tasks share a wave only where independent and file-disjoint; here every implementation step is sequential to avoid competing edits and to make failure causes clear.

### Task 1. Scaffold the app and write failing acceptance tests
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_echo/mix.exs, apps/alchemy_echo/.formatter.exs, apps/alchemy_echo/test/test_helper.exs, apps/alchemy_echo/test/support/test_peer.ex, apps/alchemy_echo/test/echo_registration_test.exs, apps/alchemy_echo/test/echo_sibling_coexistence_test.exs, apps/alchemy_echo/test/echo_q_method_agreement_test.exs, apps/alchemy_echo/test/echo_q_method_crossed_offer_test.exs, apps/alchemy_echo/test/echo_suppress_idempotent_test.exs, apps/alchemy_echo/test/echo_restore_idempotent_test.exs, apps/alchemy_echo/test/echo_unsolicited_do_test.exs, apps/alchemy_echo/test/echo_unsolicited_will_test.exs, apps/alchemy_echo/test/echo_default_off_and_pipeline_test.exs, apps/alchemy_echo/test/echo_fragmentation_test.exs, apps/alchemy_echo/test/echo_live_boot_test.exs, apps/alchemy_echo/test/echo_docs_test.exs, apps/alchemy_core/test/connection_request_option_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12

Copy the T6 test-support conventions, keeping application modules absent so tests fail at runtime and compilation can still pass via `apply/3` or module attributes. Use `TestPipeline` with `:test_transport` for S2–S10 and T6's `:peer` pattern for S11. Assert exact bytes and no trailing bytes for S3–S8; compare helper notify state with core after settled transitions for S3; verify both handler orders for S2. In S9, assert the untouched `options` map has no key 1, then `options[1]` reports `:wantyes`/`:yes` after suppression and the line reaches the session. S12 reads moduledoc and README for suppress/restore in the password or login context. Core tests cover owner-only dispatch, ordered ops, owner no-op, invalid request, unowned request, and closed/closing/queue-overflow results; include a non-ECHO fixture option to prove reuse. S11 obtains the assigned `MUD_PORT` from the environment or `.env.worktree` and uses no fallback port. Do not change current tests to make these pass.

### Task 2. Add generic connection option requests
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy_core/connection.ex, apps/alchemy_core/lib/alchemy_core/connection/negotiation.ex
**Covers:** S3, S5, S6, S11

Implement the exact `request_option/3` contract above. The Negotiation helper should call the existing owner path so output transforms and timer changes stay in one implementation. Keep all existing T3 inbound clauses untouched. Make `connection_request_option_test.exs` green, including a fixture owner unrelated to ECHO, and run the existing core connection and Telnet tests. Do not edit `apps/alchemy_telnet` or Task 1 tests.

### Task 3. Implement ECHO manifest, API and handler
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2
**Files:** apps/alchemy_echo/lib/alchemy_echo.ex, apps/alchemy_echo/lib/alchemy_echo/manifest.ex, apps/alchemy_echo/lib/alchemy_echo/handler.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11

Implement the package and interface contract. Use `AlchemyTelnet.QMethod` directly for every option-1 negotiation transition. Keep policy default refusal and optional `accept_do?`, and reconcile every helper `:wantno` synchronously. Make all new protocol and live-boot scenarios green. Run `mix test` over the umbrella, compile with warnings as errors, and format check. Preserve current core and Telnet assertions and leave their code unchanged.

### Task 4. Document ECHO usage
**Role:** tech-writer
**Tier:** pool
**Wave:** 4
**Depends on:** 3
**Files:** apps/alchemy_echo/README.md, README.md, apps/alchemy_echo/lib/alchemy_echo.ex
**Covers:** S12

Document plugin ID/key and opt-in configuration, `AlchemyEcho.suppress/1` before a password prompt, `AlchemyEcho.restore/1` after it, return values, and the close-mid-password behavior: state is per connection and disappears on close, with no log of input. Add only an ECHO subsection to the root README. Make S12 green and run the full `mix test` suite, compile and format checks once for the finished branch. A QA role should run the full suite once before the PR per project workflow.

## Risks

- **Helper/core drift.** The most important risk is a self-initiated restore: Q-method enters `:wantno` while core immediately becomes `:no`, then core hides the peer's `DONT`. The handler must settle Q-method in the same callback, and S3 must assert both states after restore. Rejected: a separate request flag or a Q-method clone.
- **Queued opposite request.** `restore/1` during an outstanding `WILL` queues a disable rather than sending early `WONT`. On peer `DO`, Q-method emits `WONT`; the handler settles `:wantno`. A focused core/plugin test should pin this transition if S3/S4 do not already cover it. Rejected: sending raw `WONT` before the outstanding offer resolves.
- **Concurrent sibling work.** T10, T16 and T9 may edit `connection.ex`. Rebase and preserve their additive changes; use the generic helper rather than an ECHO-specific branch. Rejected: broad refactoring of negotiation internals.
- **Live port and startup.** S11 needs `MUD_PORT` exported from `.env.worktree`, a free assigned port and a running database for the real application boot. Fail clearly on missing or occupied port, and tear down the peer. Rejected: a fixed test port or a fixture-only substitute for S11.
- **Lazy default state.** The existing `options/1` omits untouched owned options. S9 should treat absence as the documented default off, then verify the concrete option-1 state after a request. Rejected: prepopulating all owned options, which changes existing core and Telnet observations.

## Unresolved

No controller decision is blocking the implementation plan. The GitHub issue body could not be fetched in this environment; confirm its scope against the approved QA plan when issue access is restored.
