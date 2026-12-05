# QA Plan: Entity root integration and failure contract
**Status:** Approved
**Task:** T32 Entity root integration and failure contract (#32)
**PRD:** GitHub issue #32@5792ec2f54f5fe91bcd638145a5577993f5d1a12

## Scenarios

| Id | Scenario | Source | Mode | User-facing | Test |
|---|---|---|---|---|---|
| S1 | Attach a test entity beneath the entity root, submit target-addressed events through `AlchemyCore.EventBus`, and block the first handler while submitting the next event. Expected: the entity receives both and handles them serially in per-target order. | AC1 | automated | n | `apps/alchemy_core/test/entity_event_routing_test.exs` — assert both events reach the registered entity and a controlled overlap counter never exceeds one. |
| S2 | Crash an attached entity that has a child process while recording the entity branch, TCP listener, event bus, and tick scheduler PIDs. Expected: only that entity subtree restarts; listener, bus, scheduler and unrelated branches retain their PIDs; failure telemetry includes the entity ID, subtree, reason and restart count. | AC2 | automated | n | `apps/alchemy_core/test/entity_failure_isolation_test.exs` — force a known crash, await the replacement subtree and telemetry, then compare captured service and unrelated-branch PIDs. |
| S3 | Submit a synchronous event to an absent entity, then repeat while a registered entity is restarting. Expected: each call promptly returns the documented missing/restarting error without hanging or crashing the caller. | AC3 | automated | n | `apps/alchemy_core/test/entity_event_availability_test.exs` — assert the exact documented error variants and that a caller process remains alive. |
| S4 | Submit asynchronous events to an absent and restarting entity. Expected: events are not delivered and every drop is counted through the documented metric or telemetry, with reason and target/entity ID. | AC3 | automated | n | `apps/alchemy_core/test/entity_event_availability_test.exs` — attach an isolated telemetry handler or inspect the counter and assert one drop per submitted event and no entity delivery. |
| S5 | Attempt to attach a module that omits each required entity callback in turn. Expected: attachment fails immediately with a clear error identifying the module and missing callback(s), and no partial registration or child remains. | AC4 | automated | n | `apps/alchemy_core/test/entity_contract_test.exs` — use invalid behaviour fixtures and assert the error contents and absence from the root/registry. |
| S6 | Review (manual review checkpoint) the public attachment, entity behaviour, addressing/registration, sync/async delivery, and failure documentation against #21's container implementation needs. Expected: a container tree can attach under the entity root and route events using documented core APIs, including lifecycle and error semantics, without edits to `alchemy_core` modules. | AC5 | manual | n | Review the entity-root and event-bus module documentation/API docs against the #21 implementation boundary in issue #28's “Events, ECS, and game tick” and “Supervision and failure boundaries” sections; record gaps as failures. |

## Risk areas

- **Registry races during restart (S2–S4).** A stale registration can route work to a dead PID or briefly report an entity as available. Tests should synchronize on lifecycle/registry state rather than sleeps and assert the documented result throughout replacement.
- **Mailbox ordering and serial handling (S1).** Concurrent callers do not imply a global ordering guarantee. Assert per-target serialization and only ordering explicitly promised by the entity/bus contract.
- **Telemetry handler leaks (S2, S4).** Attach handlers with unique IDs and detach them in `on_exit`; avoid cross-test event capture, especially in async tests.
- **PID comparison flakiness (S2).** Capture stable service PIDs before the induced crash and compare after the replacement is observed; use monitors/barriers instead of timing delays.
- **Tick scheduler interaction (S2).** T31 is building the scheduler in parallel. Keep the scheduler running during the entity failure test and verify its PID remains unchanged, without asserting scheduler internals or timing policy.
- **Subtree meaning and restart counts (S2).** Define which descendants comprise the reported subtree and whether restart count is per entity or subtree; assert the documented scope and count semantics rather than a guessed counter interpretation.
- **Callback validation timing (S5).** Validation should happen before a child is started or registry entry published so failures cannot leave a partially attached entity.
- **Review drift (S6).** The test proves the core contract is implementable at the documented boundary; it does not establish #21's game-specific supervision or state-recovery policy, which remain out of scope.

### Seed data and fixtures

No external seed data is needed. Use test-only entity behaviour fixtures: a recording entity with a controllable handler barrier, a crashing entity with a child, and invalid modules missing required callbacks. Keep IDs unique per test. Reset attachments, registrations and telemetry handlers in `on_exit`.

### Accounts

None. This is an in-process library and supervision contract with no user interface or authenticated surface.

### Flags and config

No feature flags or additional runtime configuration are required. Tests should boot the normal core supervision tree and retain the real listener, event bus and scheduler processes needed for PID assertions.

### Services

No external services or ports are required. The scenarios run in the ExUnit VM and do not start a web or TCP client; the already-supervised TCP listener PID is observed locally.

### Stubs and reset

Use deterministic test entity modules and explicit message barriers rather than sleep-based timing. Attach and detach telemetry handlers by unique ID. Remove test entity registrations and terminate any remaining fixture subtree in `on_exit` so tests cannot contaminate one another.

### Setup command

From the umbrella root, run the idempotent project setup command before the suite:

```bash
bin/setup
```

The verification command for this task is `mix test`.
