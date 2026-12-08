# QA Plan: Protocol plugin: NAWS
**Status:** Approved
**Task:** T10 Protocol plugin: NAWS (#10)
**PRD:** GitHub issue #10@b44981a

## Scope

Issue #10 contains no acceptance criteria. This plan derives them from RFC 1073, the #5 plugin-per-protocol epic, and the approved T2/T3/T6 contracts. NAWS is a separate umbrella app plugin, with an independent `:protocol_handlers` registration owning only option 31. It reuses `AlchemyTelnet.QMethod` from `apps/alchemy_telnet` for negotiation. Core parsing and socket behavior remain governed by T3.

Core currently delivers handler-decoded frames to the configured `Alchemy.Session`; it does not expose handler-owned values through `Connection.info/1` or a plugin metadata store. Therefore “exposed to the rest of the system” is interpreted as a stable NAWS frame or query value delivered through the existing session contract. No core API addition is assumed. If an explicit connection metadata/query API is required, that is an open architecture decision before implementation.

## Acceptance criteria

- **AC1** — NAWS ships as its own umbrella app/plugin under the T2 manifest contract, registering a `:protocol_handlers` handler that owns option `[31]` only. It has no compile-time dependency from `alchemy_core`.
- **AC2** — The NAWS handler requests the client window dimensions using `DO 31`; a peer `WILL 31` is accepted through the T6 `AlchemyTelnet.QMethod` API, and settled repeats do not cause duplicate replies. A `WONT 31` refusal leaves the option disabled and provides no size.
- **AC3** — The handler parses valid `IAC SB 31 <width:16-bit network order> <height:16-bit network order> IAC SE` messages and exposes the resulting dimensions through the existing session-facing protocol frame/query path.
- **AC4** — The parser accepts `IAC IAC` escaping within either 16-bit dimension, reconstructing literal `0xFF` bytes before decoding the unsigned network-order width and height.
- **AC5** — Short or malformed NAWS subnegotiation payloads are ignored without raising, closing the connection, or corrupting later valid messages.
- **AC6** — Each valid dimensions update replaces the prior window size; a zero width or height is represented as unknown/unspecified for that dimension, not as a negative or wrapped value.
- **AC7** — The handler ignores negotiation and subnegotiation traffic for options it does not own. It coexists with the T6 Telnet plugin without overlapping option ownership.
- **AC8** — With NAWS enabled, T3 core guarantees remain unchanged, including fragmented Telnet parsing, bounded subnegotiation handling, stateless refusal of positive unowned options, and connection/session delivery.
- **AC9** — A live boot with the NAWS plugin registered accepts a plain TCP connection on the port read from `MUD_PORT`; the client can negotiate NAWS and send a size update which reaches the session-facing API over the real socket.

## Scenarios
| Id | Scenario | Source | Mode | User-facing | Test |
|---|---|---|---|---|---|
| S1 | Load the NAWS umbrella app through the plugin loader. Expected: its manifest has the T2 contract fields and exactly one `:protocol_handlers` registration for an option-31-only handler; core has no compile-time dependency on NAWS. | AC1 | automated | n | `apps/alchemy_naws/test/naws_registration_test.exs` — assert manifest fields, registration owner/type/module, handler `options/0 == [31]`, and loader lookup. |
| S2 | Exercise NAWS negotiation: verify the handler's initial `DO 31` offer, accept `WILL 31`, repeat the positive verb, then separately refuse with `WONT 31`. Expected: RFC 1143 Q-method states settle correctly, repeats are silent, and refusal exposes no size. | AC2 | automated | n | `apps/alchemy_naws/test/naws_negotiation_test.exs` — use `AlchemyTelnet.QMethod` and the `:test_transport` pipeline; assert exact wire bytes, state and no duplicate reply. |
| S3 | Send a valid subnegotiation with ordinary dimension bytes. Expected: width and height decode as unsigned 16-bit network-order values and the configured session receives the documented NAWS frame/query result. | AC3 | automated | n | `apps/alchemy_naws/test/naws_subnegotiation_test.exs` — use `TestPipeline.open(:test_transport, ...)`, send encoded SB bytes, and assert the session callback receives the dimensions. |
| S4 | Send a valid subnegotiation where a width or height byte is `0xFF`, encoded on wire as `IAC IAC`. Expected: the parser reconstructs the literal byte and dimensions decode correctly. | AC4 | automated | n | `apps/alchemy_naws/test/naws_subnegotiation_test.exs` — assert exact dimensions for escaped `0xFF` in each of the four byte positions. |
| S5 | Send payloads that are too short, have an invalid length, or arrive with malformed subnegotiation framing, followed by a valid update and line. Expected: malformed NAWS data is ignored and the connection remains usable. | AC5 | automated | n | `apps/alchemy_naws/test/naws_malformed_subnegotiation_test.exs` — assert no crash/frame for malformed bodies, then assert subsequent valid NAWS and line frames arrive. |
| S6 | Send multiple valid resize updates, including zero in width, height, and both. Expected: the latest update replaces the previous dimensions, with zero represented as unknown/unspecified. | AC6 | automated | n | `apps/alchemy_naws/test/naws_resize_test.exs` — assert session-facing state after each update and explicit zero-dimension representation. |
| S7 | Register NAWS beside T6 Telnet and a sibling fixture owning another option. Send traffic for option 31, T6 options 0/3/6, and the sibling option. Expected: each handler answers only its owned codes; no duplicate registration or cross-handler consumption occurs. | AC7 | automated | n | `apps/alchemy_naws/test/naws_coexistence_test.exs` — assert handler option sets, exact negotiations, and sibling subnegotiation delivery. |
| S8 | With both plugins active, replay representative T3 regression cases: fragmented IAC/SB input, oversized SB under `:truncate`, and repeated positive negotiation for an unowned option. Expected: parsing, bounds, refusal and session behavior match core's existing guarantees. | AC8 | automated | n | `apps/alchemy_naws/test/naws_core_regression_test.exs` — exercise the T3 `TestPipeline` and `AlchemyCore.Connection.Negotiation` behavior with NAWS and Telnet registered. |
| S9 | Boot core in a fresh peer with the NAWS application enabled, read `MUD_PORT` from the environment, connect using TCP, negotiate option 31 and send a dimensions SB. Expected: negotiation succeeds and the session-facing API receives the decoded update. | AC9 | automated | n | `apps/alchemy_naws/test/naws_live_boot_test.exs` — use a peer boot and `:gen_tcp` at `String.to_integer(System.fetch_env!("MUD_PORT"))`; never hard-code the port. |

## Risk areas

- The current `Connection.info/1` exposes only core negotiation state, while `Alchemy.Session` receives handler-decoded frames. The implementation must select and document a stable session-facing NAWS representation; if connection metadata/query state is a strict requirement, core needs an explicit API decision.
- The parser removes IAC doubling before dispatching `{:subnegotiation, option, payload}` to handlers. Tests must therefore validate both the parser's escaped-byte behavior and the NAWS dimension decoder, especially at the exact two-byte boundaries.
- Malformed payload expectations should preserve core's T3 framing contract: a malformed NAWS body is ignored by the option handler, while malformed Telnet framing remains subject to core parser behavior.
- S9 depends on the worktree's assigned `MUD_PORT`; the test must read it from the environment and avoid a hard-coded listener port.
- All scenarios are automated and non-user-facing. `## Sign-off readiness` is intentionally omitted.

