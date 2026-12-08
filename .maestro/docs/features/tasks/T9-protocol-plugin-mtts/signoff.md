# Sign-off: T9 Protocol plugin: MTTS
**Feature:** T9 Protocol plugin: MTTS (#9)
**Readiness:** Unverified

| Id | Scenario | Mode | User-facing | QA | User | Note |
|---|---|---|---|---|---|---|
| S1 | Load the MTTS plugin and verify manifest registration and dependency closure. | automated | n | Pass |  | Assertions reviewed. |
| S2 | Verify the connection sends exactly `IAC DO 24` on startup. | automated | n | Pass |  | `Wire.open/1` asserts exact initial bytes. |
| S3 | Verify `SEND` follows prior line output after `WILL 24`. | automated | n | Pass |  | Assertions reviewed. |
| S4 | Verify `WONT 24` produces no `SEND`. | automated | n | Pass |  | Assertions reviewed. |
| S5 | Verify ordered capture and another `SEND` for distinct `IS` values. | automated | n | Pass |  | Assertions reviewed. |
| S6 | Verify repeat and bounded cycle termination. | automated | n | Pass |  | Assertions reviewed. |
| S7 | Verify MTTS bit decoding and malformed input handling. | automated | n | Pass |  | Assertions reviewed. |
| S8 | Verify same-turn empty result delivery after `WONT 24`. | automated | n | Pass |  | Assertions reviewed. |
| S9 | Verify quiet, unanswered-offer timeout, and idle-flush close paths. | automated | n | Pass |  | Assertions reviewed. |
| S10 | Verify malformed, arbitrary-byte, empty, and oversized input handling. | automated | n | Pass |  | Assertions reviewed. |
| S11 | Verify exactly one session result after a complete cycle. | automated | n | Pass |  | Assertions reviewed. |
| S12 | Verify sibling option negotiation and subnegotiation remain unaffected. | automated | n | Pass |  | Assertions reviewed. |
| S13 | Verify crossed `WILL 24` settles through QMethod and starts the cycle. | automated | n | Pass |  | Assertions reviewed. |
| S14 | Verify the configured plugin runs the cycle over a live TCP socket. | automated | n | Pass |  | Assertions reviewed. |
| S15 | Verify pass frames and negotiation outputs are applied before the next parser event. | automated | n | Pass |  | Assertions reviewed. |
| S16 | Verify four-tuple pass preserves downstream claims and default line frames. | automated | n | Pass |  | Assertions reviewed. |
| S17 | Verify old handler return shapes remain backward compatible. | automated | n | Pass |  | Assertions reviewed. |
| S18 | Verify frames from negotiation results arrive in the same turn. | automated | n | Pass |  | Assertions reviewed. |
| S19 | Verify optional `flush/1` frames arrive before idle shutdown and handlers without it still stop normally. | automated | n | Pass |  | Assertions reviewed. |

QA reviewed the assertions in the named S1–S19 tests against each expected outcome; no coverage gaps were found. Requested focused command was attempted once in QA run `20261208T162750-qa-61f015` and exited 1 before tests ran because Mix could not find the SCM for `:ecto_sql` (Hex is missing). Existing merge-queue full-suite QA run `20261208T161406-qa-f0ca32` passed with exit 0: `alchemy_core` 267, `alchemy_mtts` 27, `alchemy_eor` 17, and `alchemy_naws` 17. HEAD reviewed: `c3ba04c`.

Controller re-ran the focused tests at `c3ba04c` on the host: `alchemy_mtts` 27/27 passed; core hook tests (S15–S19: handler_decode_pass_frames, handler_decode_backward_compat, handler_negotiate_frames, handler_flush_on_idle) 12/12 passed.
