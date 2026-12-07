# Plan: Web plugin shell
**Status:** Approved
**Task:** T52 Web plugin shell (#52)
**PRD:** GitHub issue #52@e83c82d

## Global constraints

Sources: issue #52's acceptance criteria AC1–AC6, its out-of-scope list, and the approved `qa-plan.md` @ `5aca423` (S1–S7). Every scenario is automated. None is user-facing. There is no UX document, seed data, sign-off account, or feature flag. Task 1 alone writes the tests for all seven scenarios. S5 and S7 are already committed and stay unmodified. Later tasks may not weaken those tests.

S2, S5, and S7 are regression guards for invariants already true at `e83c82d` (no socket, empty `:plugins`, core not reaching web), so they cannot fail before the change. Their red/green proof is that S5 and S7 already exist and that S2 must stay green after Task 2 adds the `:alchemy_core` dependency. S1, S3, S4, and S6 are the failing tests.

**Product shape.** Add umbrella app `apps/alchemy_web`, following `apps/alchemy_fixture_plugin`. Elixir `~> 1.20`. Shared umbrella paths: `build_path: "../../_build"`, `config_path: "../../config/config.exs"`, `deps_path: "../../deps"`, `lockfile: "../../mix.lock"`. `extra_applications: [:logger]`. `application/0` omits `:mod`. The only Mix dependency is `{:alchemy_core, in_umbrella: true}`. Application env is `plugin_manifest: AlchemyWeb.Manifest`. `AlchemyWeb.Manifest` implements `Alchemy.Plugin`. The manifest is `id: :alchemy_web`, `version: "0.1.0"`, `contract_version: Alchemy.Plugin.contract_version()`, `requires: []`, `registrations: []`, `children: []`, `migrations: nil`. The root `alchemy` release lists `alchemy_web: :load` beside the existing `alchemy_runtime: :permanent` and `alchemy_core: :permanent`. The `alchemy_plugin_fixture` release stays as it is. `apps/alchemy_runtime/mix.exs` stays as it is. `apps/alchemy_core/mix.exs` gains no dependency on `:alchemy_web`. `config :alchemy_runtime, :plugins, []` stays. No `priv/` directory.

**Out of scope.** Any listener or port, `WEB_PORT`, `WEB_BIND`, Bandit, Phoenix, PubSub, `/health` (#54), `ALCHEMY_PLUGINS` (#53), and outbound push (#55). No README edit. No change to `config/config.exs` or `config/runtime.exs`.

**Verified on this worktree, at `e83c82d` plus the QA plan commit.** These are facts, distinct from the decisions below.

- `Alchemy.Plugin` has one callback, `manifest/0`. `Alchemy.Plugin.contract_version/0` is `1`.
- `Alchemy.Plugin.Manifest`'s struct defaults `requires`, `registrations`, and `children` to `[]` and `migrations` to `nil`. `AlchemyCore.PluginLoader` still rejects a manifest whose `version` is not a binary (`valid_fields?/1`), so the version string is required even though AC2 does not name it.
- `PluginLoader.load/1` calls `Application.load/1`, reads `:plugin_manifest`, and returns `{:ok, %{ids, registrations, children}}`. `children` keeps every plugin, including `%{id: id, specs: []}`. `PluginSupervisor.init/1` drops empty `specs` before `PluginWorkerSupervisor` and starts no child for that plugin. Child ids that do start are `{:plugin, plugin_id}`.
- `PluginLoader.load/1` does not read `:alchemy_runtime, :plugins`. `PluginSupervisor` does, from `Application.get_env(:alchemy_runtime, :plugins, [])`.
- `AlchemyCore.TestPluginStartup.with_peer/4` loads synthetic apps through `TestFixtures.spec/1`. It cannot load the real `:alchemy_web` application.
- `apps/alchemy_core/test/dependency_graph_test.exs` walks compiled `.app` files (`:applications`, `:included_applications`, `:optional_applications`) and `Mix.Project.deps_tree/0`. Its `@forbidden` list already contains `:alchemy_web`, `:alchemy_runtime`, and `:phoenix`. `Mix.Project.deps_tree/0` is keyed by dependencies. The current app is not a key.
- `apps/alchemy_runtime/test/plugin_list_test.exs` asserts `Application.fetch_env(:alchemy_runtime, :plugins) == {:ok, []}` and `AlchemyRuntime.plugins() == []`.
- Root `mix.exs` `project[:version]` is `"0.1.0"`. Release spec tuples are `{app, vsn, mode}` or `{app, vsn, mode, included}`. `mix release` writes `_build/prod/rel/alchemy/releases/<version>/alchemy.rel` and copies `config/runtime.exs` for boot. It does not evaluate `runtime.exs` while building the `.rel` file. `config/config.exs` does not import `runtime.exs`.
- No test uses `@tag :release`. Nothing in `mix.exs` or the project test command excludes a tag. `release_smoke_test.exs` and `release_migrate_test.exs` are untagged except `@moduletag timeout: 300_000`, and the default `mix test` runs them.
- Umbrella `mix test` is `@recursive true`. It runs each child in this VM, one child at a time, dependencies first (`Mix.Dep.Umbrella`). A new `apps/alchemy_web/mix.exs` is therefore part of the root `mix test`. Child tests are not visible until that file exists. `apps/alchemy_core/mix.exs` ignores only `test/fixtures/migrations/`. `test/**/*_test.exs` otherwise runs. The root `.formatter.exs` already covers `apps/*/mix.exs` and `apps/*/{lib,test}/**/*.{ex,exs}`.
- `mix.lock` has no umbrella-app entries. An `in_umbrella` dependency does not change it.
- `:inet.i/1` prints a table and returns `:ok`. `:prim_inet.getstatus/1` returns `{:ok, flags}` with `:listen` and `:accepting`. `:socket.info/1` (OTP 29) returns the info map, including `num_acceptors`. `:socket.which_sockets(:tcp)` lists socket-backend TCP sockets.
- `Application.stop/1` stops that application and leaves its dependencies running. `mix test` has already called `Application.ensure_all_started/1` for the app under test before the first test.
- The Mix build lock is held only around compile tasks. It is free during ExUnit, and a nested `mix compile` from `System.cmd/3` can take it then. The same call from inside the compile task would wait on this OS process.
- `bin/setup` is idempotent and reads `DB_PORT` from the environment or `.env.worktree`. The project test command is `set -a; [ -f .env.worktree ] && . ./.env.worktree; set +a; mix test`. No port default anywhere in this task.

**Concurrent work.** T42 (entity store), T43 (container supervision: `entity.ex`, `entity/branch.ex`, `entity/contents.ex`, `entity/server.ex`, `entity_supervisor.ex`), T46 (calendar: `apps/alchemy_calendar` and one `alchemy_calendar: :load` line in root `mix.exs`), T55 (outbound receiver in `alchemy_core`, no `mix.exs` edit), and T6 (`apps/alchemy_telnet`; its current plan leaves root `mix.exs` unchanged). Do not edit those areas. The only root `mix.exs` edit is inserting `alchemy_web: :load` into the `alchemy` release. If `alchemy_calendar: :load` or a telnet line is already there, keep it. Leave the `alchemy_plugin_fixture` block untouched.

### Decision: manifest version is `"0.1.0"`

Set `version: "0.1.0"`, the same string as the Mix project version. `PluginLoader.load/1` rejects any other shape, so S4 cannot pass with the version left at `nil`. S3 asserts this string along with the AC2 fields.

Rejected: omitting `version`, because the loader treats a non-binary version as a malformed manifest. Rejected: copying the fixture's `"1.0.0"`, because that string belongs to the migration fixture, and this app's Mix version is already `"0.1.0"`.

### Decision: the web test helper does not touch the database

`apps/alchemy_web/test/test_helper.exs` is `ExUnit.start()` and nothing else. This app has no migrations and no Repo.

Rejected: `Alchemy.TestSupport.setup_database!/1`, which is what the fixture plugin's helper calls. That helper exists to migrate `fixture_plugin_notes`. Calling it here would require a database the QA plan does not use.

### Decision: S2 diffs listening sockets after dependencies are already up

`mix test` starts `:alchemy_web` before the test, and `ensure_all_started(:alchemy_web)` also starts `:alchemy_core`, whose `TcpListener` binds port `0` in `:test`. The test calls `Application.ensure_all_started(:alchemy_core)`, then `Application.stop(:alchemy_web)`, then snapshots, then `Application.ensure_all_started(:alchemy_web)`, then snapshots again. `on_exit` stops `:alchemy_web` only. The two snapshots must be equal.

The snapshot is a `MapSet` of:

- `{:inet, port}` for each `:erlang.ports/0` entry whose name is `~c"tcp_inet"` and whose `:prim_inet.getstatus/1` flags include `:listen` or `:accepting`
- `{:socket, sock}` for each `:socket.which_sockets(:tcp)` entry whose `:socket.info/1` `num_acceptors` is greater than 0, or whose `:socket.getopt(sock, {:socket, :acceptconn})` is `{:ok, true}`

Do not compile, query the Repo, or call Mix between the two snapshots. `async: false`.

The test measures `:alchemy_web`'s incremental effect with `:alchemy_core` already started: the core listener is in both snapshots, and only a socket opened by starting `:alchemy_web` itself would show up in the diff. A socket that closes during inspection is skipped. Rescue errors from `:prim_inet.getstatus/1` and `:socket.info/1` and omit that entry. When the two snapshots differ, the failure message prints the entries present in only the before snapshot and the entries present in only the after snapshot.

Rejected: asserting an empty absolute set, because the test VM already owns the distribution port, the core listener, and the Mix lock's listen socket from earlier work. Rejected: `:inet.i(:tcp)` as the assertion, because it returns `:ok` and only prints. Rejected: counting every TCP socket, because the Repo pool's client sockets are `tcp_inet` and a new checkout would flake the diff.

### Decision: S4 loads the real app from core's suite without a core dependency

`apps/alchemy_core/test/plugin_loader_web_plugin_test.exs` (`async: false`) compiles the sibling once per suite, after ExUnit has started, so the build lock is free:

`System.cmd("mix", ["compile", "--no-deps-check"], cd: <apps/alchemy_web>, env: [{"MIX_ENV", "test"}], stderr_to_stdout: true)`

Require exit status 0. The ebin directory is `_build/test/lib/alchemy_web/ebin` (umbrella root is `Path.expand("../../..", __DIR__)` from `apps/alchemy_core/test`). Assert `File.dir?/1` on that directory before `Code.prepend_path/1`. `on_exit` removes it with `Code.delete_path/1`. Then `PluginLoader.load([:alchemy_web])` in this VM. Expected snapshot: `ids == [:alchemy_web]`, `registrations == []`, `children == [%{id: :alchemy_web, specs: []}]`.

Supervisor proof runs in a fresh `:peer` started with `args: [~c"-pa" | :code.get_path()]` after that prepend, so the peer sees the new ebin. Copy the env of `:alchemy_core`, `:alchemy_runtime`, `:logger`, `:ecto`, `:ecto_sql`, `:postgrex`, and `:db_connection`, then set `:alchemy_runtime, :plugins` to `[:alchemy_web]` on the peer only. `Application.ensure_all_started(:alchemy_core)` must return `{:ok, _}`. `Supervisor.which_children(AlchemyCore.PluginSupervisor)` must be `[]`. Always `:peer.stop/1`. Do not change the parent VM's `:plugins` value. Umbrella apps share this VM, and a leaked list would fail `plugin_list_test.exs` when `alchemy_runtime` runs later.

Rejected: `{:alchemy_web, in_umbrella: true, only: :test}` on `alchemy_core`. `dependency_graph_test.exs` would then see `:alchemy_web` in the Mix deps tree and S7 would fail. Rejected: extending `TestPluginStartup`, because that helper is shared by the existing loader tests and only understands `TestFixtures` names. Rejected: compiling the sibling from `test_helper.exs` or from a compile task, because this process still holds the build lock there.

### Decision: S6 is its own untagged test in `alchemy_core`

New file `apps/alchemy_core/test/release_applications_test.exs`. `async: false`. `@moduletag timeout: 300_000`. No `@tag`. No `ExUnit` exclude. The pre-PR command runs this file.

From the umbrella root (`Path.expand("../../..", __DIR__)`), `System.cmd("mix", ["release", "alchemy", "--overwrite"], env: [{"MIX_ENV", "prod"}], stderr_to_stdout: true)`. Inherit the parent environment so `DB_PORT` and `MUD_PORT` stay available, and do not put a port number in the test. The build is expected to exit 0 both before and after `:alchemy_web` exists. Consult `_build/prod/rel/alchemy/releases/0.1.0/alchemy.rel` directly with `:file.consult/1`. Do not glob `releases/*`. The version segment is a module attribute `@root_version "0.1.0"` with a comment that it must match `version:` in the umbrella root `mix.exs`. That constant is the way this test reads the root version: `Mix.Project.config()[:version]` inside `apps/alchemy_core/test` is `alchemy_core`'s project (also `"0.1.0"` today, and not the release version if the two ever diverge), and parsing root `mix.exs` would reimplement Mix's keyword reader. Read the mode from either a 3-tuple or a 4-tuple. Assert `:alchemy_web` is `:load`, and `:alchemy_core` and `:alchemy_runtime` are `:permanent`. Do not assert tuple order or the full application list, so a sibling `:load` line such as `:alchemy_calendar` still passes.

There is no existing test that reads release start types. `release_smoke_test.exs` builds the same release and then boots a daemon; it needs `DB_PORT` and `MUD_PORT`, and it is the wrong place to turn red while the release line is absent. A second `--overwrite` build is sequential: root `mix test` finishes the core child, including S6, before the runtime child runs the smoke test. Leave the `_build/prod` tree in place.

Rejected: `@tag :release`. Nothing excludes it today, and a tag that looks optional would let a later `--exclude release` drop AC5 from the pre-PR run. Rejected: folding the assertion into `release_smoke_test.exs`. The boot assertions would fail before the `.rel` check is meaningful, and Task 1 would make an already-green boot test red.

## Waves

Two waves. Wave 1 is Task 1 alone and writes every scenario test. Wave 2 makes those tests pass. `mix.lock` is expected to stay unchanged; do not add a Hex package to force a lock edit.

Tasks 1 and 2 both list `apps/alchemy_web/mix.exs`. That share is safe because Task 2 depends on Task 1 and sits in a later wave, so the two tasks never edit the file at the same time.

### Task 1. Write failing tests for S1–S7
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_web/mix.exs, apps/alchemy_web/test/test_helper.exs, apps/alchemy_web/test/dependency_graph_test.exs, apps/alchemy_web/test/no_socket_test.exs, apps/alchemy_web/test/manifest_test.exs, apps/alchemy_core/test/plugin_loader_web_plugin_test.exs, apps/alchemy_core/test/release_applications_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7

Create `apps/alchemy_web/mix.exs` as a discovery shell so root `mix test` loads the app: the fixture path keys, `app: :alchemy_web`, `version: "0.1.0"`, `elixir: "~> 1.20"`, `start_permanent: Mix.env() == :prod`, `extra_applications: [:logger]`, `deps: []`, and no `:mod` and no `:env`. Add no `lib/` and no `priv/`. `test_helper.exs` is `ExUnit.start()` only.

Write the tests against the final contract in Global constraints. Reach `AlchemyWeb.Manifest` and `Alchemy.Plugin` through `Module.concat/1` and `apply/3`, so `MIX_ENV=test mix compile --warnings-as-errors` passes while the missing module is a failing assertion.

S2, S5, and S7 are regression guards for invariants already true at `e83c82d` (no socket, empty `:plugins`, core not reaching web), so they cannot fail before the change. Their red/green proof is that S5 and S7 already exist and that S2 must stay green after Task 2 adds the `:alchemy_core` dependency. S1, S3, S4, and S6 are the failing tests. This task still lists `apps/alchemy_web/mix.exs`; Task 2 edits the same file in wave 2 because it depends on this task.

- **S1** (`dependency_graph_test.exs`, `async: true`). Mirror the `.app` walk and the flattened `Mix.Project.deps_tree/0` walk from `dependency_graph_test.exs`. Forbidden set is exactly `[:alchemy_runtime, :phoenix]`. The current Mix app is `:alchemy_web`. Direct top-level deps (`Mix.Dep.cached/0` with `top_level`) are `[:alchemy_core]`. In both the `.app` closure and the deps tree, the only other in-umbrella app (directory under `apps/` with a `mix.exs`) is `:alchemy_core`. The compiled `.app` has no `:mod` key, and `:env` `:plugin_manifest` is `AlchemyWeb.Manifest`.
- **S2** (`no_socket_test.exs`). The listening-socket diff from the S2 decision, including the rescue/skip of `getstatus` and `info` errors and the printed differing entries. It measures `:alchemy_web`'s incremental effect with core prestarted. `on_exit` stops `:alchemy_web`.
- **S3** (`manifest_test.exs`, `async: true`). `Code.ensure_loaded?/1` and `function_exported?(module, :manifest, 0)`, then `manifest/0`. Assert the struct module is `Alchemy.Plugin.Manifest` and the field values from Global constraints, including `version == "0.1.0"`.
- **S4**. The compile, `PluginLoader.load/1` snapshot, and `:peer` supervisor assertions from the S4 decision. Assert the ebin directory exists before `Code.prepend_path/1`, and `on_exit` calls `Code.delete_path/1`. The parent `:plugins` env is unchanged at the end of the test.
- **S5.** Confirm `apps/alchemy_runtime/test/plugin_list_test.exs` exists. Do not edit it.
- **S6.** The release consult from the S6 decision: the exact `releases/0.1.0/alchemy.rel` path from `@root_version`, not a wildcard. Before the release line exists, the build exits 0 and the assertion fails because `:alchemy_web` is absent.
- **S7.** Confirm `apps/alchemy_core/test/dependency_graph_test.exs` exists and that `@forbidden` still lists `:alchemy_web`. Do not edit it.

Run, from the umbrella root, after `bin/setup` and sourcing `.env.worktree`:

`mix test apps/alchemy_web/test apps/alchemy_core/test/plugin_loader_web_plugin_test.exs apps/alchemy_core/test/release_applications_test.exs apps/alchemy_core/test/dependency_graph_test.exs apps/alchemy_runtime/test/plugin_list_test.exs`

Expected: S1, S3, S4, and S6 fail. S2, S5, and S7 pass, because they guard invariants already true at `e83c82d`. `git diff --exit-code` is clean for the two existing test files. Then `MIX_ENV=test mix compile --warnings-as-errors` passes.

### Task 2. Add the web app, manifest, and release entry
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_web/mix.exs, apps/alchemy_web/lib/alchemy_web/manifest.ex, mix.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7

Finish `apps/alchemy_web/mix.exs` from the fixture plugin. Keep the shell's path keys, Elixir version, app name, and logger extra application. Set `deps` to `[{:alchemy_core, in_umbrella: true}]` and `env: [plugin_manifest: AlchemyWeb.Manifest]`. Leave `:mod` absent. Add no other dependency.

Add `apps/alchemy_web/lib/alchemy_web/manifest.ex`:

```elixir
defmodule AlchemyWeb.Manifest do
  @moduledoc "Web plugin shell. This application starts no listener."

  @behaviour Alchemy.Plugin

  @impl true
  def manifest do
    %Alchemy.Plugin.Manifest{
      id: :alchemy_web,
      version: "0.1.0",
      contract_version: Alchemy.Plugin.contract_version(),
      requires: [],
      registrations: [],
      children: [],
      migrations: nil
    }
  end
end
```

In root `mix.exs`, insert only `alchemy_web: :load` into the `alchemy` release's `applications` list, next to the existing permanent entries. Keep every other release line, including `alchemy_plugin_fixture` and any sibling line already present.

Do not edit `apps/alchemy_core`, `apps/alchemy_runtime`, `apps/alchemy_fixture_plugin`, `config/`, `plugin_list_test.exs`, or `dependency_graph_test.exs`.

Run the Task 1 `mix test` file list and expect S1–S7 to pass. Then, from the umbrella root, with `.env.worktree` sourced: `mix test`, `MIX_ENV=test mix compile --warnings-as-errors`, and `mix format --check-formatted`. `mix.lock` stays unchanged.

## Risks

- **S2 can go green before the manifest exists.** The empty shell opens no socket. Task 2 is what adds the `:alchemy_core` dependency, and the same diff has to stay empty after that dependency's listener is already in the before snapshot.
- **S4's parent env.** A `put_env` on `:plugins` in the test process survives into the `alchemy_runtime` child and fails S5. The peer is the only place that list changes.
- **S6 cost.** One prod release build, on the order of the existing smoke build, runs inside default `mix test`. It is sequential with that smoke build, and it is not excluded.
- **Root `mix.exs` merge.** T46 adds `alchemy_calendar: :load` to the same list. S6 matches modes by app name, so both lines can coexist. Do not replace the list with a three-entry literal.
