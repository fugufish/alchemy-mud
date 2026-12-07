# QA Plan: Web plugin shell
**Status:** Approved
**Task:** T52 Web plugin shell (#52)
**PRD:** GitHub issue #52@e83c82d

## Scenarios

| Id | Scenario | Source | Mode | User-facing | Test |
|---|---|---|---|---|---|
| S1 | Compile the umbrella and inspect `apps/alchemy_web`'s compiled `.app` file and `mix.exs`. Expected: its only in-umbrella Mix dependency is `alchemy_core`, `application/0` sets no `:mod`, and its deps list never reaches `alchemy_runtime` or `:phoenix`. | AC1 | automated | n | `apps/alchemy_web/test/dependency_graph_test.exs` — mirror `apps/alchemy_core/test/dependency_graph_test.exs`'s `.app`-file and `Mix.Project.deps_tree/0` traversal, asserting the forbidden set is `[:alchemy_runtime, :phoenix]` and the only reachable in-umbrella app is `:alchemy_core`. |
| S2 | Capture the set of listening ports (`:erlang.ports/0` filtered to `inet`/listen sockets, or `:inet.i(:tcp)`) before `Application.ensure_all_started(:alchemy_web)` and again after it returns `{:ok, _}`. Expected: the two sets are identical — starting the application opens no socket. | AC1 | automated | n | `apps/alchemy_web/test/no_socket_test.exs` — snapshot listening ports via `:inet.i(:tcp)` (or `:erlang.ports/0` filtered on `{:ok, :tcp}` port info) before and after start, assert no new entry, then stop the application in `on_exit`. |
| S3 | Call `AlchemyWeb.Manifest.manifest/0` directly. Expected: `id` is `:alchemy_web`, `contract_version` equals `Alchemy.Plugin.contract_version/0`, `requires` is `[]`, `registrations` is `[]`, `children` is `[]`, and `migrations` is `nil`. | AC2 | automated | n | `apps/alchemy_web/test/manifest_test.exs` — assert each field on the returned `%Alchemy.Plugin.Manifest{}` struct, following the shape asserted in `apps/alchemy_fixture_plugin/lib/alchemy_fixture_plugin/manifest.ex`. |
| S4 | Set the runtime plugin list to `[:alchemy_web]` and run `AlchemyCore.PluginLoader.load/1`. Expected: `:alchemy_web` is accepted into the snapshot's `ids`, and starting plugins afterward leaves `AlchemyCore.PluginSupervisor` with no running child for it (empty `Supervisor.which_children/1`, or absent from it). | AC3 | automated | n | `apps/alchemy_core/test/plugin_loader_web_plugin_test.exs` — use `AlchemyCore.TestFixtures`/`TestPluginStartup` helper patterns (see `apps/alchemy_core/test/plugin_loader_order_test.exs`) with the real `:alchemy_web` application (no children declared), asserting `snapshot.ids` includes `:alchemy_web` and no supervised child starts for it. |
| S5 | With the committed config unchanged, run `AlchemyRuntime.PluginListTest`. Expected: `config :alchemy_runtime, :plugins` is still `[]` and `AlchemyRuntime.plugins()` returns `[]`. | AC4 | automated | n | `apps/alchemy_runtime/test/plugin_list_test.exs` — existing test; rerun unmodified and assert it still passes after this task lands. |
| S6 | Build a prod release (`MIX_ENV=prod mix release alchemy --overwrite`) and inspect the generated release's application list (parse `_build/prod/rel/alchemy/releases/<vsn>/alchemy.rel` or the `start.script`/`start_clean.script` application tuples). Expected: `alchemy_web` appears with load type `:load`, and `alchemy_core` and `alchemy_runtime` still appear with `:permanent`. | AC5 | automated | n | `apps/alchemy_core/test/release_applications_test.exs` (umbrella-root concern, housed with the other release-shape test if one exists, otherwise new) — shell out to `mix release alchemy --overwrite` in `MIX_ENV=prod`, then `:file.consult/1` the generated `.rel` file and assert the three `{app, :load \| :permanent}` entries. Cost: one full prod compile + release build (~30-90s); run it as its own `@tag :release` test so routine `mix test` can exclude it if the suite tags slow release builds, matching any existing convention — otherwise include it untagged. |
| S7 | Compile `alchemy_core` and run `AlchemyCore.DependencyGraphTest`. Expected: core's compiled `.app` file and Mix deps tree still never reach `:alchemy_web`, `:phoenix`, or `:alchemy_runtime`. | AC6 | automated | n | `apps/alchemy_core/test/dependency_graph_test.exs` — existing test; rerun unmodified and assert it still passes (the `@forbidden` list already includes `:alchemy_web`). |

## Risk areas

- **Socket detection false negative/positive (S2).** `:inet.i(:tcp)` or `:erlang.ports/0` can include sockets opened by unrelated OTP applications already running in the test VM (e.g. the test runner's own node distribution port, or a sibling app started earlier in the suite). The test must diff before/after snapshots, not assert an absolute empty set, and must isolate `:alchemy_web` start/stop so unrelated apps don't pollute the comparison.
- **Release build cost and environment (S6).** Building a real prod release is slower and more sensitive to local `MIX_ENV=prod` compile warnings/config than the rest of the suite. It must use `--overwrite` to stay idempotent across repeated runs and must not depend on secrets or runtime config that isn't set in CI/dev. Confirm whether the existing suite already tags any release-build test as slow/excluded and follow that convention for S6.
- **Dependency graph tests re-asserting unchanged behavior (S1, S7).** S7 is already committed and passing; this task's job is to make sure adding `alchemy_web` doesn't change its forbidden set or weaken the assertion inadvertently. S1 must specifically assert `:alchemy_runtime` and `:phoenix` are unreachable from `:alchemy_web`, not just that `:alchemy_core` is reachable — a lax test would still pass if the new app pulled in extra deps.
- **Plugin loader test touching a real OTP app (S4).** Unlike the other loader tests, which use synthetic `TestFixtures` applications, S4 must load/start the actual `alchemy_web` .app from the umbrella. Watch for ordering/isolation issues if `:alchemy_web` is already started elsewhere in the suite (e.g. via `test_helper.exs`); stop it in `on_exit` if the test starts it.
- **Manifest struct defaults drifting (S3).** `Alchemy.Plugin.Manifest` gives `requires`, `registrations`, and `children` default values via `defstruct`; S3 should assert the manifest's actual returned values, not just that defaults exist, in case a future edit explicitly sets a non-empty value.

### Seed data and fixtures

None. No database, HTTP, or session fixtures are needed — this task adds a dependency-free OTP application shell with an empty manifest. S6 generates a disposable `_build/prod/rel/alchemy` release artifact; no cleanup beyond what `mix release --overwrite` already handles.

### Accounts

None. No player-visible or authenticated flow exists in this task.

### Flags and config

No new application env beyond `:plugin_manifest` (compile-time, set in `apps/alchemy_web/mix.exs`). No `WEB_PORT`/`WEB_BIND`/`ALCHEMY_PLUGINS` wiring is in scope for T52 (tracked separately in #53/#54). `config :alchemy_runtime, :plugins` stays `[]` in committed config (S5 only re-verifies this).

### Services

None required to run this suite. No database, web listener, or game listener is started by these tests. (If `WEB_PORT`/`DB_PORT` are needed for any unrelated suite run in this worktree, read them from `.env.worktree`, assigned via `maestro ports`; this task's own scenarios don't bind any port.)

### Stubs and reset

No stubs needed. S2 must stop `:alchemy_web` in `on_exit` after starting it so the port snapshot doesn't leak into later tests. S4 must stop any supervised processes it starts and restore the runtime plugin list configuration after the test (see the restore pattern in `apps/alchemy_core/test/plugin_loader_order_test.exs`/`TestPluginStartup`). S6's release build writes under `_build/prod`, which is already gitignored and safe to leave or clean between runs.

### Setup command

Run `bin/setup` from the umbrella root. It is idempotent; this task's tests need no database or external service beyond the standard umbrella compile.
