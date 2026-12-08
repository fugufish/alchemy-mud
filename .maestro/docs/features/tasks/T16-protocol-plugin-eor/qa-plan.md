# QA Plan: Protocol plugin: EOR
**Status:** Approved
**Task:** T16 Protocol plugin: EOR (#16)
**PRD:** GitHub issue #16@b44981a

## Scope

T16 adds End of Record (EOR, option 25; `IAC EOR` is byte 239) as its own umbrella plugin in the #5 family. It follows the T2 manifest and `:protocol_handlers` contract and reuses `AlchemyTelnet.QMethod` from the T6 `alchemy_telnet` app; core must not acquire a compile-time dependency on this plugin. The EOR handler owns option 25 alone and coexists with the baseline Telnet plugin and sibling option plugins.

Core already parses `IAC <unrecognized-command-byte>` into `{:command, byte}` and dispatches command events through protocol handler `decode/2`. It has no prompt marker: outbound `{:text, text}` passes through the core NVT encoder. Scope one minimal core extension to distinguish a prompt from ordinary text and expose it to protocol handler encoding (for example, a `{:prompt, text}` presentation message with the same ordinary text encoding). When local EOR negotiation is `YES` because the peer accepted server `WILL EOR`, the EOR plugin appends exactly `IAC EOR` to that marked prompt. Ordinary text remains unchanged, and prompts without accepted EOR remain unmarked. This is the sole anticipated core change; parser framing and negotiation ownership remain core responsibilities.

## Acceptance criteria

- **AC1** — EOR ships as its own umbrella Mix app/plugin with a manifest containing `id`, `version`, and `contract_version`, and one `:protocol_handlers` registration whose handler owns option `[25]`. The plugin is enabled through the T2 loader/connection registration path; `alchemy_core` has no compile-time dependency on it.
- **AC2** — The handler offers `WILL 25` to the client and accepts inbound `DO 25` (server/local side). It uses the exported T6 RFC 1143 Q-method helper, not a second implementation. Once the local side is `YES`, duplicate `DO 25` causes no additional reply.
- **AC3** — On inbound `DONT 25`, the option is disabled and the handler does not restart negotiation or emit a duplicate reply. An explicit later server offer may negotiate again. An unsolicited client `WILL 25` is refused with `DONT 25`; inbound `WONT 25` settles the remote side without negotiation chatter. Repeated settled verbs do not create a reply loop.
- **AC4** — Once server `WILL 25` has been accepted (`local: :yes`), a marked outbound prompt is encoded as ordinary text followed by exactly `IAC EOR` (`255, 239`). Before acceptance or after refusal/disable, no EOR bytes are appended. Ordinary text never receives EOR, including while the option is enabled.
- **AC5** — Inbound `IAC EOR` is consumed as a Telnet command event, does not appear in line or session data, and does not disturb bytes before or after it in the same stream or across fragmented reads. It does not negotiate or mutate option 25 state.
- **AC6** — With baseline Telnet and sibling handlers (including fixtures representing MTTS/NAWS/ECHO) registered together, the EOR handler answers and consumes only option 25 traffic. Sibling option negotiation and subnegotiation payloads remain intact; EOR does not claim another handler's option.
- **AC7** — A real TCP boot with EOR enabled from the plugin registration connects on the worktree's `MUD_PORT`, completes `WILL 25` / `DO 25` negotiation, and returns EOR-terminated marked prompt bytes over the socket. The port is read from `MUD_PORT` in `.env.worktree`, never hard-coded.
- **AC8** — Core T3 guarantees remain unchanged with EOR active: split Telnet sequences reassemble, escaped IAC data is preserved, oversized subnegotiation follows configured policy, and unowned positive negotiation verbs are refused statelessly.

## Scenarios

| Id | Scenario | Source | Mode | User-facing | Test |
|---|---|---|---|---|---|
| S1 | Load the EOR app through the plugin loader and assert its manifest registration is owned by the EOR plugin, uses `:protocol_handlers`, and resolves to a handler with `options/0 == [25]`. Inspect the core dependency closure and assert it does not include the EOR app. | AC1 | automated | n | `apps/alchemy_eor/test/eor_registration_test.exs` — assert manifest/registration, loader resolution, handler option ownership, and absence from `alchemy_core`'s compile-time dependency closure. |
| S2 | Start the handler and verify it offers `WILL 25`; accept with `DO 25`, then send duplicate `DO 25`. Expected: exact negotiation bytes, local state `YES`, and no duplicate response after settlement. Assert the state transitions use `AlchemyTelnet.QMethod`. | AC2 | automated | n | `apps/alchemy_eor/test/eor_negotiation_test.exs` — drive server offer and peer acceptance through `AlchemyCore.Connection.Negotiation`; assert exact replies and option state. |
| S3 | Exercise peer refusal (`DONT 25`), an unsolicited `WILL 25`, peer `WONT 25`, repeated negative/positive verbs, and a later explicitly requested fresh server offer. Expected: correct disable/refusal behavior and no negotiation loop or unsolicited re-offer. | AC3 | automated | n | `apps/alchemy_eor/test/eor_negotiation_test.exs` — assert `DONT 25` refusal where appropriate, settled state, and bounded exact reply sequences for refusal and renegotiation. |
| S4 | Send ordinary text and a marked prompt before negotiation, then accept `WILL 25` with `DO 25` and send both again; finally disable with `DONT 25` and send another prompt. Expected: only accepted marked prompts end in exactly `IAC EOR`; all text content is NVT-encoded once, and ordinary text is never terminated with EOR. | AC4 | automated | n | `apps/alchemy_eor/test/eor_prompt_test.exs` — use the test transport and assert exact bytes for pre-accept, accepted, ordinary-text, and post-disable output. Include a core encoder/pipeline assertion for the prompt message hook. |
| S5 | Send `left`, `IAC EOR`, and `right\r\n` in one chunk, then repeat with `IAC EOR` split between writes. Expected: EOR is consumed as `{:command, 239}`, no command byte leaks into data, and surrounding data produces the same intact logical line(s). Option negotiation state is unchanged. | AC5 | automated | n | `apps/alchemy_core/test/telnet_parser_test.exs` — assert command event and preserved framing; `apps/alchemy_eor/test/eor_command_test.exs` — assert handler passes EOR command without changing negotiation state or producing frames. |
| S6 | Register EOR alongside baseline Telnet and distinct-option sibling fixtures; send `DO 25`, sibling negotiation verbs, and sibling subnegotiation. Expected: EOR responds only to 25, sibling handlers receive their own events and intact payloads, and unowned option state is not claimed by EOR. | AC6 | automated | n | `apps/alchemy_eor/test/eor_sibling_coexistence_test.exs` — assert exact responses, owning handler notifications, and unchanged sibling subnegotiation bytes using T6/T3 fixture patterns. |
| S7 | Boot an isolated real listener with EOR registered, connect a plain TCP client using the `MUD_PORT` value loaded from `.env.worktree`, negotiate option 25, and cause a marked prompt to be sent. Expected: live socket sees `WILL 25` and, after `DO 25`, prompt text followed by `IAC EOR`. | AC7 | automated | n | `apps/alchemy_eor/test/eor_live_boot_test.exs` — use the T6 `TestPeer` pattern; assert configured port equals `System.fetch_env!("MUD_PORT")` and exact socket bytes. |
| S8 | With EOR active, run representative T3 regressions: split negotiation bytes, escaped `IAC IAC`, oversized subnegotiation under configured policy, and repeated positive verbs for an unowned option. Expected: core's existing parse, size-limit, and stateless-refusal guarantees are unchanged. | AC8 | automated | n | `apps/alchemy_eor/test/eor_core_regression_test.exs` — exercise each regression with EOR registered and assert parser frames, connection survival/disconnect policy, and a refusal for every unowned positive verb. |

### Seed data and fixtures

No persistent seed data is required. Use isolated ExUnit fixtures: test transport for handler and prompt cases; T3 protocol fixtures for unrelated sibling option ownership; and a fresh `:peer` boot for the live socket scenario. EOR command cases use byte 239 (`IAC EOR`).

### Accounts

None. All scenarios are automated protocol tests; there is no user-facing sign-off.

### Flags and config

Enable the EOR plugin in the test peer's `:alchemy_runtime, :plugins` configuration and register its protocol handler key in `AlchemyCore.TcpListener` connection options. For live boot, read `MUD_PORT` from `.env.worktree`/environment; tests that do not need the configured port should bind port 0. Do not hard-code ports.

### Services

The live socket scenario uses the worktree's `MUD_PORT` from `.env.worktree` (currently `26590` in this checkout; resolve the current value with `maestro ports` before use). The application also requires its configured `DB_PORT` for runtime configuration; use `.env.worktree`. No web service is needed.

### Stubs and reset

Use `AlchemyCore.TestTransport` for in-memory cases and the existing T3 `TestPeer` startup helper for real-socket isolation. Close client sockets and stop the peer in `after`/`try` cleanup so reruns begin with a free `MUD_PORT`. Reset handler state per connection; no shared option state or external service data is retained.

### Setup command

From the umbrella root, run the repository's idempotent `bin/setup` command before tests. Ensure `.env.worktree` supplies the required `MUD_PORT` and `DB_PORT` values.

## Risk areas

- Core currently distinguishes ordinary output only as `{:text, text}` and has no explicit prompt boundary. AC4 therefore scopes a minimal core presentation-message/encoder extension so protocol handlers can mark prompts. Keep that extension narrow: preserve ordinary text encoding and prompt text encoding, then append EOR only from the EOR handler when local option 25 is accepted. This core addition is the main integration risk and must have a core-level test alongside the plugin test.
- Core's parser already emits unrecognized `IAC` commands as `{:command, byte}`, so byte 239 should be consumed through the existing command decode path; changing Telnet line framing or negotiation internals is not required by AC5.
- Core's negotiation layer suppresses duplicate positive verbs once an option is `:yes`, but its tracked states are not the complete RFC 1143 Q-method. The plugin must reuse `AlchemyTelnet.QMethod` for its own per-connection option state and keep that helper state synchronized with core replies and inbound events, especially on refusal, timeout, and disable.
- Sibling options MTTS/NAWS/ECHO may not all be available when T16 implementation starts. Use T3-style isolated fixture handlers for missing siblings, and replace fixtures with the real plugins when available; retain the exact ownership assertions.
- S7 needs a real `MUD_PORT` listener while the ordinary test application may be running on port 0. Use a fresh peer and precheck the configured port as T6 does; avoid concurrent live-boot tests sharing the same port.
- No scenario is user-facing, so `## Sign-off readiness` is intentionally omitted.
