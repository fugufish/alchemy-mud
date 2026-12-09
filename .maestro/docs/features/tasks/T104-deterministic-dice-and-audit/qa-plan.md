# QA Plan: Deterministic dice and audit
**Status:** Approved
**Task:** T104 Deterministic dice and audit (#104)
**PRD:** GitHub issue #104@047a8f6

## Scenarios

| Id | Scenario | Source | Mode | User-facing | Test |
|---|---|---|---|---|---|
| S1 | Rolling the same roll request twice with the same seed and RNG algorithm version produces an identical roll, an identical trace, and an identical resulting next RNG/entity state both times. | AC1 | automated | n | `apps/alchemy_core/test/dice_determinism_test.exs` — `same seed, algorithm version, and roll request reproduce the same roll, trace, and next state` |
| S2 | A completed roll's trace carries the ruleset version, action id, actor id, the seed or RNG algorithm and version, every die rolled, every explosion, any advantage/disadvantage choice, every modifier, the running and final totals, and the outcome. | AC2 | automated | n | `apps/alchemy_core/test/dice_trace_test.exs` — `completed roll trace carries ruleset version, actor, seed, dice, explosions, modifiers, totals, and outcome` |
| S3 | A roll whose explosion chain would exceed the documented bound returns the documented error; the roll's total is neither shortened nor otherwise altered to fit. | AC3 | automated | n | `apps/alchemy_core/test/dice_explosion_bound_test.exs` — `explosion chain beyond the documented bound returns the documented error without altering the total` |
| S4 | When persisting the audit record for a resolved action fails, the entity handler does not apply the roll's outcome to entity state. | AC4 | automated | n | `apps/alchemy_core/test/roll_audit_apply_test.exs` — `entity does not apply outcome when the audit insert fails` |
| S5 | When the audit record persists and the entity applies the outcome, the audit record's status becomes applied. | AC5 | automated | n | `apps/alchemy_core/test/roll_audit_apply_test.exs` — `audit record status becomes applied once the entity applies the outcome` |
| S6 | Applying the same resolved action a second time with the same idempotency key does not reapply the outcome or change the audit record's applied status. | AC5 | automated | n | `apps/alchemy_core/test/roll_audit_idempotency_test.exs` — `second apply with the same idempotency key does not reapply the outcome` |
| S7 | When the audit record persists but entity dispatch of the outcome fails, the audit record stays unapplied and names the action id and actor id. | AC6 | automated | n | `apps/alchemy_core/test/roll_audit_dispatch_failure_test.exs` — `audit record stays unapplied and names action id and actor id when entity dispatch fails` |
| S8 | Replaying `resolve` from a captured snapshot, seed, and intent reproduces the outcome and trace stored in that roll's audit record. | AC7 | automated | n | `apps/alchemy_core/test/roll_replay_test.exs` — `replay from captured snapshot, seed, and intent matches the stored audit record's outcome and trace` |
| S9 | A production roll draws its seed from a secure, non-predictable source by default; tests inject a fixed seed explicitly rather than relying on that default source. | AC8 | automated | n | `apps/alchemy_core/test/dice_seed_source_test.exs` — `production seeding uses a secure source while tests inject a fixed seed` |
| S10 | Dice and roll-resolution modules carry RNG state explicitly through their arguments and return values; a static scan finds no call that seeds or draws from Erlang's process-global `:rand` state. | AC9 | automated | n | `apps/alchemy_core/test/dice_rng_neutrality_test.exs` — `dice and roll modules carry RNG state explicitly with no process-global :rand calls` (static source scan of the relevant dice/roll modules) |

## Risk areas

- Determinism must be checked against the full roll pipeline (dice, explosions, advantage/disadvantage, modifiers) and not just the raw die draws; a test that only compares final totals could pass even if intermediate trace entries diverge between runs.
- Trace completeness (S2) should be exercised on a roll that actually exercises every listed field at once — including at least one explosion and an advantage/disadvantage choice — otherwise an omitted field in an untested combination could go unnoticed.
- The explosion bound test must assert the error is the documented one (not a generic timeout/crash) and must independently verify the total was not computed and truncated before the bound check ran.
- The audit-before-apply ordering (S4, S5, S7) is the core correctness property of this task: construct the audit-insert and entity-dispatch failures as true faults in that single step (e.g. a forced repo error, a dead entity process) rather than skipping the step, so the test proves ordering and not just absence of a call.
- Idempotency (S6) must assert both that the outcome is not reapplied (no duplicate component change/event) and that the audit row itself is unchanged — a test that only checks "no crash on replay" would miss a silent double-apply.
- S7's requirement to name the action id and actor id in the unapplied record should be asserted on the actual persisted record fields, not merely on a log line, so the record alone is enough to diagnose a stuck roll.
- Replay (S8) must reuse the exact snapshot, seed, and intent captured at resolution time, not a freshly built equivalent snapshot, since subtle snapshot differences (derived fields, timestamps) are the most likely source of replay drift.
- S9 and S10 are implementation-hygiene checks rather than behavioral ones; scope the static scan in S10 to the dice/roll-resolution modules this task adds, mirroring `ruleset_neutrality_test.exs`'s scoped-source-scan approach, so legitimate `:rand` usage elsewhere in the codebase isn't flagged.
- This task depends on the ruleset contract merged in #120 (T105): `roll_context` must flow through `Alchemy.Ruleset.resolve/3` unchanged by this task, and the entity apply/dispatch step must be the same single applier path described in `Alchemy.Ruleset.Resolution`'s moduledoc (the entity handler that called the facade is the sole applier) — tests should attach to that path rather than inventing a parallel apply step.

This task has no UI or user-facing behavior. All scenarios are backend ExUnit tests over dice resolution, audit persistence, and entity apply/dispatch ordering; sign-off readiness is not applicable.

### Seed data and fixtures

No database seed is required beyond the audit table created by this task's own migration. Tests should use a stub or fixture ruleset registration (following `ruleset_facade_test.exs`'s pattern) with fixed intents, immutable snapshots, and explicit injected seeds. Audit-insert and entity-dispatch failure scenarios (S4, S7) should force the failure deterministically (e.g. a repo changeset error, a stopped/unavailable entity process) rather than relying on timing.

### Accounts

None. All scenarios run as backend ExUnit tests with no authenticated session.

### Flags and config

No external feature flag service is required. Tests must inject a fixed seed and a pinned RNG algorithm version explicitly; no test should depend on the production default seed source. The documented explosion bound must be read from its real configured/constant value rather than hard-coded separately in the test, so the test tracks the documented bound if it changes.

### Services

Use the repository's normal `mix test` environment and local Postgres test database for the audit-record migration and persistence tests. No web or mud service or dynamic port is needed.

### Stubs and reset

Use per-test stub ruleset registrations and isolated entity processes so registrations and audit rows cannot leak between cases. Each test that forces an audit-insert or dispatch failure must restore normal behavior afterward (e.g. via `on_exit`) and must not leave a dangling unapplied audit row visible to other tests. Use Ecto sandbox mode for audit-table isolation between tests.

### Setup command

`true` (no interactive setup; ExUnit fixtures, the Postgres sandbox, and service lifecycle are managed by the test suite).
