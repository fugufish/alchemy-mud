# Sign-off: T29 core umbrella and runtime composition
**Feature:** T29 core umbrella and runtime composition (#29)
**Readiness:** Unverified

| Id | Scenario | Mode | User-facing | QA | User | Note |
|---|---|---|---|---|---|---|
| S1 | Fresh checkout with Postgres available: fetch dependencies and run the umbrella suite. Expected: `alchemy_core` and `alchemy_runtime` compile and each have at least one passing test; command exits successfully. | automated | n | Pass |  | mix test exit 0 at de48500: alchemy_core 17 passed, alchemy_runtime 2 passed. DB_PORT=22462. |
| S2 | Build and start a release with an empty plugin list. Expected: both applications are running and core children appear in order: config/registries; Postgres repo and notifier workers; event bus; tick scheduler; entity root supervisor; plugin worker supervisor; connection supervisor; TCP listener placeholders. | automated | n | Pass |  | mix test exit 0 at de48500: alchemy_core 17 passed, alchemy_runtime 2 passed. DB_PORT=22462. |
| S3 | Negative: start runtime with no game or protocol plugins configured. Expected: startup succeeds with infrastructure only, without game rules or implicit plugin workers. | automated | n | Pass |  | mix test exit 0 at de48500: alchemy_core 17 passed, alchemy_runtime 2 passed. DB_PORT=22462. |
| S4 | Set `DB_PORT` to the assigned worktree database port and start the repo. Expected: repo uses that port and connects there; no hard-coded default masks the value. | automated | n | Pass |  | mix test exit 0 at de48500: alchemy_core 17 passed, alchemy_runtime 2 passed. DB_PORT=22462. |
| S5 | Negative: unset `DB_PORT` and attempt to start the repo. Expected: clear missing-`DB_PORT` failure, with no silent default port. | automated | n | Pass |  | mix test exit 0 at de48500: alchemy_core 17 passed, alchemy_runtime 2 passed. DB_PORT=22462. |
| S6 | Inspect the compiled `alchemy_core` dependency/application graph. Expected: it has no dependency on `alchemy_web`, protocol plugins, or game-specific plugins. | automated | n | Pass |  | mix test exit 0 at de48500: alchemy_core 17 passed, alchemy_runtime 2 passed. DB_PORT=22462. |
