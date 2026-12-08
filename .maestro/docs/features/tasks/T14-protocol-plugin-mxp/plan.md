# Plan: Protocol plugin: MXP
**Status:** Draft
**Task:** T14 Protocol plugin: MXP (#14)
**PRD:** GitHub issue #14@4666708

## Global constraints

Source of truth: approved `qa-plan.md` @ `4fc239b` (AC1–AC9, S1–S9). Issue #14 has no acceptance criteria of its own. There is no PRD, architecture, or UX document. All nine scenarios are automated and none is user-facing. No seed data, accounts, sign-off fixture, migration, or default-on flag is needed. Use the idempotent `bin/setup`; it provisions the local database using `DB_PORT` from `.env.worktree`.

**Scope.** Add `apps/alchemy_mxp`, an independent umbrella app with one `:protocol_handlers` registration, key `:mxp`, owning Telnet option 91. Use `AlchemyTelnet.QMethod` from the existing `alchemy_telnet` app. Implement negotiation, the once-per-enable MXP-start subnegotiation, session state frames, and a narrow tagged-output format with plain-text fallback. Reuse the negotiation-frame hook from T9 (MTTS, PR #65); T14 makes no core changes.

**Dependency.** PR #65 must merge to main before the MXP handler task. The controller merges `origin/main` into this branch after #65 lands. The scaffold/failing tests and pure output formatter can proceed before that merge; S4 tests target the T9 four-tuple contract. T12 (ECHO) also edits core negotiation and connection code, so T14 must not edit `apps/alchemy_core/lib/**`.

Out of scope:

- a general MXP or HTML parser, templating system, inbound MXP response parser, or changes to inbound line framing;
- default plugin registration, release composition, `config/**`, `apps/alchemy_telnet/**`, and other protocol apps;
- any change under `apps/alchemy_core/lib/**`, core metadata or notifier payload API, changes to `Connection.info/1`, or a core `{:mxp, _}` encoder;
- README changes outside one new MXP subsection. Sibling sessions T7/T8/T9/T11/T12/T13 may edit their own app, core, and README subsection in parallel. Keep T14's README block independent.

### Verified project facts

Checked against this worktree at `66ca94d` and T9's PR #65 branch diff against `main`; facts about the T9 hook are verified in that diff and become available to this branch only after the controller's merge. These are observations, not proposals.

- `Alchemy.Protocol.Handler.init/1` returns only `{:ok, state, outs}`. PR #65 adds `{:ok, state, outs, frames}` as an allowed `negotiate/2` return alongside its existing three-tuple. `decode/2` can also return frames. The T9 diff additionally adds a `flush/1` optional callback; MXP does not use it.
- `AlchemyCore.Connection` initializes handlers before the session. `init_session/1` passes `%{connection: self(), peer: ..., options: ...}` to the session. Its inbound `run_event/2` calls `Negotiation.inbound/3` for verbs, then `apply_ops/2`; PR #65 adds an `{:frames, frames}` operation to `apply_ops/2`, delivered through the existing `handle_frames/2`. `Connection.info/1` reports core option state but no handler-owned data.
- The private `Connection.encode/2` offers an outbound message to handlers in order. The first `{:ok, bytes, state}` wins. Unclaimed `{:text, text}` and `{:prompt, text}` use `AlchemyCore.Telnet.Encoder.escape/1`; any other unclaimed message is logged and dropped. Thus a `{:mxp, ...}` message must be claimed by MXP even while inactive.
- `Connection.Negotiation` owns option routing, suppresses settled repeats, updates the local side when `DO` confirms `WILL`, and converts handler subnegotiation output to a Telnet command. In PR #65, `Negotiation.call/5` appends `{:frames, frames}` after that call's output and transform operations. Thus an MXP-start subnegotiation in `outs` is enqueued before the active frame is delivered, and any output returned by the session in response follows the start bytes.
- `AlchemyTelnet.QMethod` is pure, with `:us` meaning WILL/DO and `:him` meaning DO/WILL. Core may suppress a redundant negative confirmation before it reaches a handler; the helper's module docs explain how to settle `:wantno` locally.
- `AlchemyNaws.Handler` and `AlchemyEor.Handler` are sibling app precedents for manifest registration, Q-method use, option isolation, and default-off operation. EOR shows that a handler owns outbound special bytes while core's text fallback stays generic. `apps/alchemy_telnet/test/support/test_peer.ex` and `AlchemyCore.TestPipeline` are test precedents for live boot and session capture.
- The committed runtime plugin list is empty. `AlchemyCore.TcpListener` resolves `:protocol_handlers` registration keys. The configured production session is `AlchemyCore.Session.Noop`; tests must provide a capturing session. `MUD_PORT` and `DB_PORT` come from environment or `.env.worktree`; test listeners that do not prove the assigned port can bind `0`.
- The Telnet parser removes wire-level doubled IAC before handler dispatch. `Encoder.escape/1` performs NVT escaping, including doubled `0xFF`, and must run on MXP text output once; the MXP-start `IAC SB 91 IAC SE` is emitted by `Negotiation` rather than passed through `escape/1`.

### Assumptions to verify in Task 1

- **A1.** The MXP umbrella app's test code path includes `AlchemyCore.TestPipeline`, `AlchemyCore.TestTransport`, and `AlchemyTelnet.QMethod` through `in_umbrella` dependencies. Compile and call each in a scaffold test. If test-support loading differs, copy only the small test driver into MXP's `test/support`; do not edit sibling tests.
- **A2.** Umbrella test scheduling leaves the assigned `MUD_PORT` free for S9. Precheck the port and report a clear collision. Do not substitute port `0` for S9.
- **A3.** After PR #65 is merged into this branch, S4 proves the T9 four-tuple negotiation frames reach the session after the call's output operations. Before that merge, keep the red S4 test as a contract test. `init/1` still returns only a three-tuple and runs before the session.

### Decision: transition frames use the existing session callback

The session initializes MXP as inactive. On the Q-method `:us` transition to `:yes`, the MXP handler returns `{:ok, state, [{:subnegotiation, 91, <<>>}], [{:mxp, :active}]}` from `negotiate/2`. On a transition away from `:yes` or a pending offer's refusal/timeout, it returns `{:ok, state, outs, [{:mxp, :inactive}]}` once. A settled duplicate produces no frame. The T9 hook delivers frames synchronously through `Alchemy.Session.handle_frame/2` before the connection handles the next inbound event. For an accepted `DO 91`, `Negotiation.call/5` appends the frame operation after the start subnegotiation and transform operations; the start bytes are queued before the active frame, and session output produced in response follows them. The session may also see an inactive frame on the first refused pending offer; it still starts from inactive. Tests assert that `Connection.info/1` remains unchanged.

Return state frames only as the fourth element of `negotiate/2`'s return tuple. Keep Telnet verbs and the MXP-start subnegotiation in `outs`; do not place frames in `outs` or add a negotiation output variant. Do not send frames from handler `init/1`: its contract remains a three-tuple, and it runs before `init_session/1`. No core edit or new callback is required in T14.

Rejected: a new `{:frame, term()}` negotiation output and core changes. PR #65 already provides the four-tuple frame path. Rejected: a new `Connection.info/1` field. It would expose plugin-owned state through a core metadata API and require polling by the session. Rejected: `notify: pid` as the product signal. The configured session is a module/state pair inside the connection, not a separate process receiving that notification. Rejected: interpreting negotiation bytes as a decoded frame. Core does not feed its own outbound bytes to handlers.

### Decision: one MXP outbound message owns active and inactive output

The session pushes or returns `{:mxp, mode, segments}` where `mode` is one of `:open | :secure | :locked | :reset`, and `segments` is an ordered list of `{:markup, binary}` (trusted, explicitly authored MXP) and `{:text, binary}` (literal user-provided text). Example: `{:mxp, :secure, [{:markup, "<B>"}, {:text, player_name}, {:markup, "</B>"}]}`. A mode-only transition uses an empty segment list. The handler claims every valid `{:mxp, ...}` message, whether active or inactive. `{:text, _}` and `{:prompt, _}` continue to pass through existing handlers/core fallback. No `Connection.encode/2` change is needed.

When active, emit the exact mode sequence followed by segments, then NVT-escape the complete resulting text chunk once with `Encoder.escape/1`; this doubles a literal IAC but leaves the ASCII ESC mode sequence intact. Preserve authored markup/entities byte for byte. Escape literal text in open/secure/reset tagged output in this order: `&` to `&amp;`, `<` to `&lt;`, `>` to `&gt;`. `:locked` is verbatim by MXP definition, so its literal text is not entity-escaped. Never parse user text as markup. An inactive message emits no MXP mode sequence: strip syntactically complete authored tags from each markup segment, decode the built-in literal entities `&amp;`, `&lt;`, `&gt;`, `&quot;`, and `&apos;` once, retain unknown named entities literally, append `{:text, _}` segments unchanged, then NVT-escape once. This fallback occurs inside MXP's `encode/2`; an unclaimed `{:mxp, ...}` would otherwise be dropped by core.

Rejected: adding `{:mxp, ...}` fallback to core. Core has no reason to know MXP's authored markup or its plain-text projection. Rejected: accepting an undifferentiated HTML string. It cannot distinguish trusted tags from player text without an unsafe guess. Rejected: an output transform. It would see every protocol's bytes, not just explicit MXP messages.

### Decision: mode values and default behavior follow Zuggsoft MXP 1.0

[Zuggsoft's MXP specification](https://www.zuggsoft.com/zmud/mxp.htm) assigns `ESC[0z` to open for the current line, `ESC[1z` to secure for the current line, `ESC[2z` to locked for the current line, and `ESC[3z` to reset (close open tags, restore open mode and default text properties). A newline returns modes 0, 1, or 2 to the current *default* mode. The default starts open; only lock-open `ESC[5z`, lock-secure `ESC[6z`, and lock-locked `ESC[7z` change it. This task does not expose modes 4–7, so its default remains open across newlines; `:reset` emits code 3 and does not create a persistent lock. Active `{:mxp, :secure, ...}` with a newline inside its content has secure semantics only until that newline; a caller must send another secure mode sequence for later secure content. The plugin does not simulate client-side mode state.

Rejected: mapping `:locked` to code 7 or `:reset` to code 0. Code 7 changes the persistent default; code 0 only selects open for a line and does not close secure tags or reset text properties.

### Decision: malformed authored markup degrades to literal text

The fallback stripper scans only `{:markup, binary}` segments. Remove complete syntactically valid element tokens, including nested start/end tags, while keeping intervening text. A tag name starts with ASCII letter and continues with letters, digits, or underscore; allow quoted attributes and treat `>` inside matching quotes as data. No element stack, tag semantics, or recursive expansion is needed. An incomplete token such as `<B`, a malformed token such as `<3bad>` or an unclosed quoted attribute, and a stray `<` are copied literally. A valid but unknown tag is removed because it was explicitly authored as markup. Unknown or malformed entities remain literal. Decode only the five built-in entities listed above, once, so `&amp;lt;` becomes `&lt;`, not `<`. A malformed token must not consume following plain text. Each message/segment is a complete authored unit; do not buffer an incomplete token across output messages. S5 covers nested, malformed, incomplete, quoted-attribute, and entity fixtures.

Rejected: a regex that removes every `<...>` span. It can eat text after an unclosed quote or turn malformed user-authored content into missing output. Rejected: a full HTML/MXP DOM parser. This task only needs deterministic plain-text projection for explicit markup segments.

### Package and invariants

`apps/alchemy_mxp/mix.exs` depends on `{:alchemy_core, in_umbrella: true}` and `{:alchemy_telnet, in_umbrella: true}`. Its application environment points `:plugin_manifest` to `AlchemyMxp.Manifest`; the sole registration is `%Alchemy.Plugin.Registration{type: :protocol_handlers, key: :mxp, owner: :mxp, module: AlchemyMxp.Handler, ...}`. `AlchemyMxp.Handler.options/0 == [91]`. `AlchemyMxp.Output` is a pure formatter/stripper used by the handler. There is no persistent data or migration.

The handler offers `WILL 91` on initialization. It accepts `DO 91` on `:us`, refuses an unsolicited `WILL 91` on `:him` with `DONT 91`, and handles `DONT`/`WONT`, timeout, and settled repeats through Q-method. Only the `:us` transition to `:yes` sends `{:subnegotiation, 91, <<>>}`; core encodes it as `<<255, 250, 91, 255, 240>>`. `decode/2` consumes only option-91 subnegotiations (returning no frame for an unrecognized/empty payload), and passes lines, commands, and other options unchanged. The handler's active state is Q-method `:us == {:yes, _}`, not a second boolean. On disable, it stops tagging output immediately. A later re-enable can be tested by calling a pure `request_offer/1` helper and emitting its returned operation in a fresh driver; the running connection has no public renegotiation command, as in the EOR precedent. S3 must not imply `Connection.push/2` can renegotiate.

The first `encode/2` claimant wins. Tests register MXP before any fixture that might claim `{:mxp, ...}`. Every other handler must pass this message. With MXP absent, core drops it by its documented fallback; callers should use `{:text, _}` when no MXP plugin is registered.

### Commands and setup

Source `.env.worktree` without hard-coded ports, run `bin/setup`, then use `mix test` for the full suite, `MIX_ENV=test mix compile --warnings-as-errors`, and `mix format --check-formatted`. S9 reads `System.fetch_env!("MUD_PORT")`, prechecks that port, boots a fresh peer with only test-scoped `:alchemy_mxp` registration and a capturing session, connects with `:gen_tcp`, and closes both socket and peer in cleanup. Other listener tests bind port `0`. Do not mutate committed `config/**`.

## Waves

Task 1 is the sole wave-1 task and writes failing tests for every S1–S9. Task 2 implements the pure output formatter and may proceed before PR #65 merges. After the controller merges `origin/main` containing PR #65, Task 3 implements the handler against that hook. Task 4 documents the finished contract. Run the full suite after Task 3 and once more before the PR under the required QA role; use `maestro feature check` and review each diff.

### Task 1. Scaffold `apps/alchemy_mxp` and write failing tests for S1–S9
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_mxp/mix.exs, apps/alchemy_mxp/lib/alchemy_mxp/manifest.ex, apps/alchemy_mxp/lib/alchemy_mxp/handler.ex, apps/alchemy_mxp/lib/alchemy_mxp/output.ex, apps/alchemy_mxp/test/**
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9

Create an independently compiling umbrella app with manifest, handler, and output placeholders. Add the nine QA-named test files: registration, negotiation, start, session state, output (S5/S6), coexistence, core regression, and live boot. Use a capturing session and the T3 pipeline fixtures. Lock exact wire bytes, Q-method state, `{:mxp, :active | :inactive}` frame timing through T9's four-tuple `negotiate/2` return, `{:mxp, mode, segments}` behavior, all four mode values, malformed fallback, and real socket boot. S9 must assert the assigned `MUD_PORT`, start bytes, tagged output while active, and plain text after disable. Assert non-MXP option ownership and parser regressions in S7/S8. Do not edit existing tests, core, Telnet, README, or config. Compile the scaffold with warnings as errors and demonstrate that all new scenario tests fail for missing behavior, not a missing module or test harness. If A1 fails, add only MXP-local test support.

### Task 2. Implement pure MXP output formatting and stripping
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_mxp/lib/alchemy_mxp/output.ex
**Covers:** S5, S6

Implement a pure renderer for the exact `{:mxp, mode, segments}` contract. Return bytes for active output or inactive plain text; use `Encoder.escape/1` once at the handler boundary, or specify clearly if the output module owns that one call. Preserve authored markup in active output, escape literal text only where MXP parses entities, and implement the bounded, per-segment fallback scanner and one-pass built-in entity decoding. Do not change tests, handler, core, or sibling apps. Run the output unit tests; they may remain partly red until Task 3 wires the handler.

### Task 3. Implement the MXP manifest and handler
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2, PR #65 merged to main and then into this branch by the controller
**Files:** apps/alchemy_mxp/lib/alchemy_mxp/manifest.ex, apps/alchemy_mxp/lib/alchemy_mxp/handler.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9

Implement one option-91 registration and Q-method state machine, start subnegotiation, four-tuple negotiation returns carrying state transition frames, and `{:mxp, mode, segments}` encoding through `AlchemyMxp.Output`. Follow PR #65's exact output order: negotiation start before active frame, and active frame before any session output it triggers. Return `:pass` for ordinary text and unrelated messages/events. Keep re-offer helper pure and document its lack of a live connection entry point. Run `bin/setup` if needed, then the full `mix test`, compile warnings gate, and format check. Fix implementation failures without weakening the red scenario assertions. Do not edit `apps/alchemy_core/lib/**`.

### Task 4. Document MXP enablement and output contract
**Role:** tech-writer
**Tier:** pool
**Wave:** 4
**Depends on:** 3
**Files:** README.md
**Covers:** S1, S4, S5, S6, S9

Add only a `### MXP (option 91)` subsection under `## Telnet socket server`, leaving sibling subsections untouched, including T9's MTTS subsection. Explain default-off configuration (`:alchemy_mxp` in plugin list and `:mxp` in connection `protocol_handlers`), dependency on `alchemy_telnet`, `WILL 91`/`DO 91` and MXP-start bytes, the `{:mxp, :active | :inactive}` session frames delivered through T9's four-tuple negotiation hook, the `{:mxp, mode, segments}` output contract and plain-text fallback, exact 0/1/2/3 sequences and newline default behavior, and assigned `MUD_PORT`. Do not edit code or tests.

## Risks

- **PR #65 sequencing.** The four-tuple `negotiate/2` contract must be present before Task 3 implements and runs the MXP handler. The controller merges it from `origin/main`; T14 does not recreate or cherry-pick the hook. T12 also changes core negotiation and connection files.
- **Frame operation timing.** `init/1` still returns only a three-tuple and runs before session initialization. The handler emits frames only from inbound/timeout negotiation. PR #65 queues each call's output and transform operations before delivering its frames. S4 tests active and inactive timing.
- **Core/Q-method drift.** A timeout or refusal must clear the helper's pending offer, and a disable must settle `:wantno` as the Q-method docs require. Otherwise the handler could tag output while core thinks option 91 is off. S2–S4 compare state, signal, and wire bytes.
- **Output escaping.** Passing the Telnet start command through `Encoder.escape/1` doubles its IAC. Failing to escape tagged text can misframe a literal IAC. S3 and S5 separate command bytes from text bytes.
- **Authored markup fallback.** A broad regex can erase content after malformed markup. The scanner copies malformed/incomplete tokens, strips only complete valid tags, and retains nested text; S5 locks representative cases. This is a deliberate plain-text projection, not an MXP interpreter.
- **README merge.** Siblings may add nearby README blocks. Task 4 inserts one independent MXP subsection after the controller has merged T9; no T14 task edits core.
- **Live port contention.** S9 uses the assigned `MUD_PORT`, prechecks availability, and closes its isolated peer. Other tests use ephemeral ports. Never hard-code a port.

## Unresolved

None for T14. Release inclusion and any later notifier payload for MXP output remain separate product decisions; this plan makes no default configuration or release change.
