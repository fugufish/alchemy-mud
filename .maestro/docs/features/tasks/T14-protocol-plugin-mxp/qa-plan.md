# QA Plan: Protocol plugin: MXP
**Status:** Approved
**Task:** T14 Protocol plugin: MXP (#14)
**PRD:** GitHub issue #14@4666708

## Scope

Issue #14 has no acceptance criteria. This plan derives them from the Zuggsoft MXP protocol brief (Telnet option 91 and line-mode escape sequences), the #5 plugin-per-protocol epic, and the approved T2/T3/T6 contracts. MXP is its own umbrella app, registers one `:protocol_handlers` handler owning option 91 only, and reuses `AlchemyTelnet.QMethod`; core must not acquire a compile-time dependency on MXP.

The current handler contract delivers decoded frames to the configured session and supports outbound message encoding, but does not expose handler-owned option state through `Connection.info/1`. Tests should verify the agreed session-facing active signal through the existing session/frame path. Output fallback is defined narrowly: MXP owns wrapping/encoding MXP line-mode and tagged output when active, and escaping user text for literal tag characters; when inactive, MXP-specific markup is stripped and only the plain text content is emitted. It does not add a general markup/template API, change core connection metadata, or change core Telnet parsing. The precise signal/message shape is an architecture decision to resolve before implementation.

## Acceptance criteria

- **AC1** — MXP ships as an independent umbrella plugin app with a T2 manifest and one `:protocol_handlers` registration for an option-91-only handler. `alchemy_core` has no compile-time dependency on MXP.
- **AC2** — The handler negotiates option 91 through `AlchemyTelnet.QMethod`: it offers `WILL 91` and accepts peer `DO 91`, refuses a peer-initiated `WILL 91` with `DONT 91`, handles `DONT`/`WONT`, and emits no duplicate replies for settled repeats.
- **AC3** — Once option 91 is enabled by the peer, the handler sends the MXP-start subnegotiation `IAC SB 91 IAC SE` exactly once for that enable transition. Repeated settled negotiation does not restart MXP; a later disable and successful re-enable starts a new MXP session.
- **AC4** — The configured session can observe whether MXP is active through a stable session-facing signal. Active state follows successful negotiation, becomes inactive on refusal/disable, and does not require a new core connection metadata API.
- **AC5** — With MXP active, output supports line-mode `ESC[<n>z` mode controls for open, secure, locked, and reset states, plus tagged element/entity output. Disabled output is plain text: MXP tags and mode controls are stripped while their text content remains; the plugin does not add a general markup language or alter inbound line parsing.
- **AC6** — User-provided literal text escapes `<`, `>`, and `&` as MXP-safe entities before insertion into tagged output, preventing user text from being interpreted as MXP markup. Already-authored MXP tags/entities remain available only through the plugin's explicit tagged-output path.
- **AC7** — MXP owns only option 91 and coexists with T6 Telnet and sibling option handlers. Negotiations and subnegotiations for other options pass to their owners without being consumed or rewritten by MXP.
- **AC8** — With MXP active, T3 core guarantees remain intact: fragmented Telnet sequences reassemble, bounded subnegotiation behavior is preserved, unowned positive options are refused statelessly, and session delivery remains stable.
- **AC9** — A live boot with MXP registered accepts a TCP connection on `MUD_PORT` read from the environment, negotiates option 91, emits MXP start, and returns active tagged output and inactive plain-text fallback over the real socket. No port is hard-coded.

## Scenarios
| Id | Scenario | Source | Mode | User-facing | Test |
|---|---|---|---|---|---|
| S1 | Load the MXP umbrella app and inspect its manifest and loader registration. Expected: the T2 fields are valid, the sole handler registration is MXP-owned, `options/0 == [91]`, and the core dependency closure excludes MXP. | AC1 | automated | n | `apps/alchemy_mxp/test/mxp_registration_test.exs` — assert manifest, loader resolution, handler ownership/options, and dependency closure. |
| S2 | Exercise initial `WILL 91`, peer `DO 91`, unsolicited peer `WILL 91`, `DONT`/`WONT`, and repeats after each settled state. Expected: Q-method state transitions are correct, `WILL` is refused with `DONT`, and settled repeats are silent. | AC2 | automated | n | `apps/alchemy_mxp/test/mxp_negotiation_test.exs` — use `AlchemyTelnet.QMethod` with the test transport; assert exact bytes, state and silent repeats. |
| S3 | Enable option 91, send duplicate positive negotiation, disable, then explicitly re-enable. Expected: each successful enable transition emits exactly one `IAC SB 91 IAC SE`, with no duplicate start on settled repeats. | AC3 | automated | n | `apps/alchemy_mxp/test/mxp_start_test.exs` — assert exact start subnegotiation bytes and count across enable/disable/re-enable transitions. |
| S4 | Observe the session-facing active signal before negotiation, after accepted enable, after disable/refusal, and after re-enable. Expected: the signal matches option state and uses the documented existing session/frame delivery path. | AC4 | automated | n | `apps/alchemy_mxp/test/mxp_session_state_test.exs` — exercise handler through `TestPipeline` and assert session receives each state transition. |
| S5 | Encode each supported mode control (open, secure, locked, reset), tagged element/entity output, and the same content with MXP disabled. Expected: active mode controls/tags are exact; disabled output contains only plain text, with tags and controls removed and text content preserved. | AC5 | automated | n | `apps/alchemy_mxp/test/mxp_output_test.exs` — assert exact active wire bytes and deterministic tag-stripping fallback for each mode/tag fixture. |
| S6 | Insert user strings containing `<`, `>`, and `&` into tagged output, including combinations and adjacent tag boundaries. Expected: user text is entity-escaped and cannot create or terminate MXP tags; explicitly authored markup remains intact. | AC6 | automated | n | `apps/alchemy_mxp/test/mxp_output_test.exs` — assert exact entity escaping for user text and unchanged authored tags on the tagged-output path. |
| S7 | Register MXP with baseline T6 Telnet and sibling handlers for distinct options; send option 91, T6 options 0/3/6, sibling negotiation, and sibling subnegotiation. Expected: each handler receives only its owned protocol traffic and MXP leaves sibling bytes intact. | AC7 | automated | n | `apps/alchemy_mxp/test/mxp_coexistence_test.exs` — assert option sets, exact negotiation responses, and sibling subnegotiation delivery. |
| S8 | With MXP registered, replay T3 regressions: fragmented IAC/SB input, oversized subnegotiation under configured policy, and repeated positive negotiation for unowned options. Expected: core parsing, bounds, refusal and session behavior are unchanged. | AC8 | automated | n | `apps/alchemy_mxp/test/mxp_core_regression_test.exs` — exercise the T3 pipeline/parser and assert framing, configured size policy, refusal and session survival. |
| S9 | Boot an isolated listener with MXP registered using the worktree `MUD_PORT`, connect over TCP, negotiate option 91, then request active tagged output and disabled plain text after refusal/disable. Expected: exact start and output bytes arrive through the socket. | AC9 | automated | n | `apps/alchemy_mxp/test/mxp_live_boot_test.exs` — use a fresh peer and `:gen_tcp`; read and assert the listener port with `System.fetch_env!("MUD_PORT")`. |

### Seed data and fixtures

No persistent seed data is required. Use the existing core test transport/pipeline for handler cases, T3 fixture handlers for unrelated sibling options, and a fresh peer for live TCP. Fixtures should cover all four MXP modes, simple elements/entities, nested text content for stripping, and literal `<`, `>`, `&` user strings.

### Accounts

None. All scenarios are automated protocol tests; there is no user-facing sign-off.

### Flags and config

Enable `:alchemy_mxp` in the test peer's `:alchemy_runtime, :plugins` configuration and register its handler key in connection options. For live boot, read `MUD_PORT` from `.env.worktree`/environment. Tests not requiring the configured port should bind port 0. Do not enable MXP in committed default configuration.

### Services

The live scenario uses the worktree-assigned `MUD_PORT`; resolve it with `maestro ports`. Runtime database configuration uses the assigned `DB_PORT` from `.env.worktree`. No web service is needed.

### Stubs and reset

Use `AlchemyCore.TestTransport` for in-memory negotiation and encoding, the T3 protocol fixtures for sibling ownership, and the T6-style peer helper for the real listener. Close sockets and stop the peer in cleanup. Reset handler/Q-method state per connection; no external or persistent data is retained.

### Setup command

From the umbrella root, run the repository's idempotent `bin/setup` command before tests. Ensure `.env.worktree` provides the assigned `MUD_PORT` and `DB_PORT` values.

## Risk areas

- **Session-facing state is unresolved.** Existing protocol handlers deliver frames through the session contract, but core does not expose arbitrary handler state through `Connection.info/1`. Decide the active/inactive signal shape and delivery timing within the existing frame path before implementation; do not assume a new core metadata API.
- **Outbound message ownership is unresolved.** Confirm the tagged-output message shape and how the session requests a mode transition. Keep the contract limited to MXP output and plain-text fallback rather than adding general-purpose markup infrastructure.
- MXP escape modes have distinct server/client and secure/locked semantics in the spec. The required mode controls must be mapped to exact `ESC[<n>z` values from the approved protocol reference before implementation; tests should use named modes and assert those exact values.
- Tag stripping must preserve text nodes and entities correctly, including nested tags and malformed/incomplete authored markup. Define malformed markup handling in the plugin without changing core line framing.
- `AlchemyTelnet.QMethod` is a library in the T6 app. Ensure the MXP app depends on T6 as a sibling umbrella app and that the plugin remains independently registered; core must not depend on either protocol plugin.
- The T3 parser unescapes Telnet-level `IAC IAC` before handler dispatch. MXP start tests must distinguish Telnet framing from literal MXP payload bytes.
- The live boot depends on the worktree's assigned `MUD_PORT`; read it from the environment and avoid hard-coded ports or concurrent listeners on that port.
- All scenarios are automated and non-user-facing. `## Sign-off readiness` is intentionally omitted.
