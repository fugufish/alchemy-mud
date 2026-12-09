# QA Plan: Protocol plugin: MCCP
**Status:** Approved
**Task:** T8 Protocol plugin: MCCP (#8)
**PRD:** GitHub issue #8@4fadaf8

## Scope

T8 adds MCCP2 (option 86, COMPRESS2) as its own umbrella Mix plugin in the #5 protocol-plugin family. It follows the T2 manifest and single `:protocol_handlers` registration pattern. `alchemy_core` must not gain a compile-time dependency on the plugin. The handler owns option 86 and reuses the exported `AlchemyTelnet.QMethod` helper from T6 for RFC 1143 negotiation state.

Only MCCP2 is in scope. MCCP1 (option 85) and MCCP3 (option 87, client-to-server compression) are out of scope for v1 and remain unowned; core must statelessly refuse positive `DO`/`WILL` requests with `WONT`/`DONT` on every request. MCCP2 is server-to-client only: inbound client bytes are parsed as ordinary Telnet/NVT input and are never decompressed.

On accepting `DO 86`, the plugin emits the exact `IAC SB 86 IAC SE` start marker. The T3 connection applies each negotiation send before the `output_transform/1` gate operation, so that marker (and all prior queued bytes) stays uncompressed and the transform begins on the first subsequent output byte. No core transform-gate ordering change is indicated. The plugin's transform uses one zlib stream per connection, flushes each write so an open stream can be incrementally inflated by the client, and provides a clean finish/resource-release path on connection teardown and any supported compression end. The current protocol handler contract has no teardown callback; if the transform cannot own and clean up its zlib resource on process exit, add the smallest lifecycle notification needed in core and cover it directly.

## Acceptance criteria

- **AC1** — MCCP2 is a separate umbrella Mix app with a T2 manifest (`id`, `version`, `contract_version`) and exactly one `:protocol_handlers` registration for an MCCP handler that owns option `[86]`. It loads through the plugin registration path; `alchemy_core` has no compile-time dependency on it.
- **AC2** — The handler offers `WILL 86`, accepts `DO 86`, and reuses `AlchemyTelnet.QMethod` for its RFC 1143 state. Duplicate settled positive verbs do not create negotiation loops. `DONT 86` disables/stops compression without an unsolicited re-offer.
- **AC3** — After acceptance, the server sends exactly `IAC SB 86 IAC SE` as raw, uncompressed bytes. Every byte emitted after that marker is transformed by one continuous zlib stream for that connection; bytes before and including the marker are untouched.
- **AC4** — Each transform write flushes the zlib stream for prompt client rendering. A client can inflate each received partial chunk while the stream remains open, and inflating the complete stream reproduces byte-for-byte the expected NVT-encoded text, Telnet negotiation, and subnegotiation output after the marker.
- **AC5** — `DONT 86` stops further compressed output according to MCCP2 lifecycle semantics. Disconnect/stream finish cleanly finishes compression where applicable and releases the zlib state/resource; repeated teardown does not leak or double-close it.
- **AC6** — MCCP2 is outbound only. Client data, including ordinary lines and Telnet negotiation/subnegotiation bytes, reaches the existing parser/handlers unchanged; no inbound decompression is attempted.
- **AC7** — With baseline Telnet and sibling option handlers registered alongside MCCP, each handler receives only its owned option traffic; baseline Telnet and sibling negotiation/subnegotiation continue to work while MCCP output is active.
- **AC8** — A real TCP boot with MCCP enabled through the plugin registration accepts a raw client on the worktree `MUD_PORT`; the client sees the raw start marker and can inflate subsequent live output to the exact expected NVT bytes. `MUD_PORT` is read from `.env.worktree`, never hard-coded.
- **AC9** — Representative T3 core guarantees remain intact with MCCP active: split input sequences, escaped IAC bytes, oversized frames/subnegotiation policy, output queue behavior, and stateless refusal of unowned options are unchanged.

## Scenarios

| Id | Scenario | Source | Mode | User-facing | Test |
|---|---|---|---|---|---|
| S1 | Load the MCCP app through the plugin loader and assert the manifest identity, one `:protocol_handlers` registration, owner, resolved handler, and `options/0 == [86]`. Inspect core's compile-time dependency closure to ensure it excludes the MCCP app. | AC1 | automated | n | `apps/alchemy_mccp/test/mccp_registration_test.exs` — manifest/loader registration and dependency closure assertions. |
| S2 | Verify initial `WILL 86`, accept with `DO 86`, repeat `DO 86`, then disable with `DONT 86`; separately send unsolicited `WILL 86` and settled repeated verbs. Assert exact replies, QMethod states, and no re-offer or reply loop. | AC2 | automated | n | `apps/alchemy_mccp/test/mccp_negotiation_test.exs` — drive the real exported `AlchemyTelnet.QMethod` through the handler and `AlchemyCore.Connection.Negotiation`. |
| S3 | With an accepted option, emit output before acceptance, the acceptance response, and subsequent output. Assert raw pre-accept bytes and exact raw `IAC SB 86 IAC SE`; assert only later bytes are zlib data. Decompress subsequent bytes and compare to expected NVT output. | AC3 | automated | n | `apps/alchemy_mccp/test/mccp_transform_test.exs` — test-transform pipeline and exact byte boundary, including the accepting reply and start marker. |
| S4 | Emit several separate writes after activation, including text, a negotiation response and subnegotiation. Incrementally inflate after each write without closing the stream, then finish/inflate all data and compare the exact concatenated NVT bytes. Assert one zlib stream is used across writes. | AC4 | automated | n | `apps/alchemy_mccp/test/mccp_transform_test.exs` — per-write sync-flush decodability, shared stream identity, and exact decompressed output. |
| S5 | Disable compression after activation and exercise disconnect/stream finish, including teardown with pending output. Assert no later bytes are compressed after a supported end, final stream data is valid, zlib resources close once, and no process/resource remains after disconnect. | AC5 | automated | n | `apps/alchemy_mccp/test/mccp_lifecycle_test.exs` — `DONT 86`, stream finish, disconnect cleanup, and repeated teardown cases. |
| S6 | After MCCP2 negotiation, send ordinary client text, split Telnet negotiation, and subnegotiation bytes. Assert exact parser/session events and no inflater invocation or altered inbound bytes. | AC6 | automated | n | `apps/alchemy_mccp/test/mccp_inbound_test.exs` — client-to-server data remains on the normal T3 parser path. |
| S7 | Register baseline Telnet, MCCP, and a sibling fixture owning a distinct option. Negotiate each option and exchange sibling subnegotiation while MCCP output is active. Inflate output and assert baseline/sibling replies and payloads are intact and correctly ordered. | AC7 | automated | n | `apps/alchemy_mccp/test/mccp_sibling_coexistence_test.exs` — real baseline handler plus sibling fixture; assert ownership and wire bytes. |
| S8 | Boot an isolated peer with the MCCP plugin configured and listener on `MUD_PORT`. Connect a raw TCP client, accept `WILL 86`, read the uncompressed marker, then inflate live post-marker output while the stream remains open and compare exact expected bytes. | AC8 | automated | n | `apps/alchemy_mccp/test/mccp_live_boot_test.exs` — follow T6/T16 peer setup; assert configured port equals `System.fetch_env!("MUD_PORT")` and never hard-code it. |
| S9 | With MCCP registered, run representative T3 regressions: fragmented negotiation/input, escaped IAC, oversized SB handling under both configured policies as practical, unowned positive options (including 85 and 87), and output queue handling during compression. | AC9 | automated | n | `apps/alchemy_mccp/test/mccp_core_regression_test.exs` — assert existing parser, queue and refusal contracts while the transform is active. |

### Seed data and fixtures

No persistent seed data is required. Use `AlchemyCore.TestTransport` for deterministic transform, negotiation, and lifecycle cases; the real `AlchemyTelnet.Handler` and a T3-style distinct-option sibling fixture for coexistence; and an isolated `:peer` boot for the live TCP scenario. Use fixed byte fixtures for expected NVT output and inflate test data with Erlang `:zlib`.

### Accounts

None. All scenarios are automated protocol tests and this task adds no user-visible surface.

### Flags and config

Enable the MCCP app/plugin using the T2 plugin configuration and register its key in `AlchemyCore.TcpListener` connection options. Register baseline Telnet and sibling options in coexistence cases. For cases not testing the configured listener, bind port 0. Do not enable MCCP1 or MCCP3; assert they remain unowned and statelessly refused.

### Services

The live TCP scenario uses `MUD_PORT` from `.env.worktree` (resolve the current assignment with `maestro ports`). Runtime configuration also requires the worktree `DB_PORT`; load values from `.env.worktree`. No web service is needed.

### Stubs and reset

Use the existing T3 test transport and T6/T16 peer patterns. Start with a fresh connection and zlib stream per case. Ensure test cleanup closes sockets, stops peers, and finishes/closes any test-owned zlib handles, so repeated runs leave no stream state or occupied `MUD_PORT`.

### Setup command

From the umbrella root, run the idempotent `bin/setup` command. Ensure `.env.worktree` provides the assigned `MUD_PORT` and required `DB_PORT`.

## Risk areas

- The T3 gate is ordered correctly for the MCCP2 start marker: negotiation output is sent before the gate applies the newly returned transform. Verify both the `DO 86` accepting response and `IAC SB 86 IAC SE` remain raw, and that the first subsequent output is compressed. A regression here corrupts the very first compressed bytes.
- Core currently has no protocol-handler teardown callback. Process exit normally reclaims process-owned resources, but the explicit requirement to finish the zlib stream and release state should be verified. If explicit finish cannot be implemented within the existing transform lifecycle, keep any core addition minimal and coordinate carefully with concurrent T9/T12 edits to `connection.ex`, `connection/negotiation.ex`, and `protocol/handler.ex`.
- Zlib flush semantics must allow incremental inflate without ending/restarting the stream. Tests should prove both per-write visibility and full-stream byte fidelity; a flush per write must not accidentally create multiple streams.
- `DONT 86` behavior needs a precise definition for queued output and whether MCCP may be restarted on the same connection. Ensure handler, QMethod state, and core's tracked option state agree and do not emit raw bytes in the middle of an unfinished zlib stream.
- MCCP1 and MCCP3 are deliberately unowned in v1. Core's stateless refusal behavior is expected to handle repeated requests; include option 85/87 explicitly in regression coverage.
- Live tests use a real configured port and can collide with another process or concurrent worktree test. Read the assigned value via `maestro ports`/`.env.worktree`, precheck it, and isolate the listener in a peer.
- Sibling worktrees T9 and T12 currently touch the same core connection files. Any required teardown hook or connection change has elevated merge-conflict risk; keep it narrow and retain direct regression coverage for T3 transform ordering and connection shutdown.
