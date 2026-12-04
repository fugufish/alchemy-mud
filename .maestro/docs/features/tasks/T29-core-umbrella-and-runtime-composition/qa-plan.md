# QA Plan: Core umbrella and runtime composition skeleton
**Status:** Approved
**Task:** T29 Core umbrella and runtime composition skeleton (#29)
**PRD:** GitHub issue #29@4473e5f

## Scenarios

| Id | Scenario | Source | Mode | User-facing | Test |
|---|---|---|---|---|---|
| S1 | Fresh checkout with Postgres available: fetch dependencies and run the umbrella suite. Expected: `alchemy_core` and `alchemy_runtime` compile and each have at least one passing test; command exits successfully. | AC1 | automated | n | Scripted `mix deps.get && mix test`; assert per-app coverage. |
| S2 | Build and start a release with an empty plugin list. Expected: both applications are running and core children appear in order: config/registries; Postgres repo and notifier workers; event bus; tick scheduler; entity root supervisor; plugin worker supervisor; connection supervisor; TCP listener placeholders. | AC2 | automated | n | Release smoke test: assert running applications and ordered core supervisor children. |
| S3 | Negative: start runtime with no game or protocol plugins configured. Expected: startup succeeds with infrastructure only, without game rules or implicit plugin workers. | AC2 | automated | n | ExUnit or release smoke case for empty plugin list and absence of game/plugin children. |
| S4 | Set `DB_PORT` to the assigned worktree database port and start the repo. Expected: repo uses that port and connects there; no hard-coded default masks the value. | AC3 | automated | n | ExUnit config test or scripted startup assertion using `.env.worktree` / `maestro ports db`. |
| S5 | Negative: unset `DB_PORT` and attempt to start the repo. Expected: clear missing-`DB_PORT` failure, with no silent default port. | AC3 | automated | n | ExUnit config test or scripted startup assertion with `DB_PORT` unset. |
| S6 | Inspect the compiled `alchemy_core` dependency/application graph. Expected: it has no dependency on `alchemy_web`, protocol plugins, or game-specific plugins. | AC4 | automated | n | Scripted Mix dependency graph check. |

## Risk areas

- Umbrella app boundaries can drift if runtime or core gains a transitive dependency on web or plugin applications; verify the compiled dependency graph rather than relying only on direct `mix.exs` declarations.
- Supervisor child order is part of startup composition. Assert the actual child specification order, including placeholder workers, so accidental reordering is caught.
- Release smoke coverage must distinguish applications being started from merely being included in a release. Inspect the running release and supervisor tree.
- Database configuration can accidentally retain a framework default. Test both an overridden `DB_PORT` and the missing-variable failure path, with the worktree-assigned port.
- Postgres availability and assigned worktree port are prerequisites for the fresh-checkout integration scenario; do not assume a fixed local port.
- An empty plugin list should remain a supported runtime state, with no game rules or plugin workers created as implicit defaults.
