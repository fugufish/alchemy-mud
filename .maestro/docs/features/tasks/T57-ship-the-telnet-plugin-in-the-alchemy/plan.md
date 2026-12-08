# Plan: Ship the telnet plugin in the alchemy release and enable it by default
**Status:** Approved
**Task:** T57 Ship the telnet plugin in the alchemy release and enable it by default (#57)
**PRD:** GitHub issue #57@36b24ff9b62ab7881c65241564510cd6ef5d3683

## Global constraints

Source of truth: approved `qa-plan.md` at `1b35f78` (AC1–AC3, S1–S4). Every scenario is automated, and none is user-facing. There is no architecture or UX document. No seed data, sign-off accounts, flags, or `.maestro/signoff/*.local.json` are needed. The only setup command is `mix deps.get`.

This revision follows reviewer run `20261208T171909-reviewer-ebbb7b`. The live half of S2 does not use `notify: self()` from the test process. The peer is started with `connection: :standard_io` and no distribution, and a send from that peer to the parent pid does not arrive. S2 records handler events on a collector process that lives on the peer. The in-process `TestPipeline` half still uses `notify: self()`, because that connection runs in the test VM.

GitHub issue #57's body was not readable from this worktree (`gh` returned HTTP 401). The requirements below are the approved QA plan plus the controller brief. The PRD line pins the same commit the QA plan pins.

**Scope.**
1. Include `:alchemy_telnet` in the `alchemy` release with start mode `:load`.
2. Enable it in the default runtime config: `config :alchemy_runtime, :plugins, [:alchemy_telnet]`, and wire `:telnet_baseline` into the TcpListener connection's `protocol_handlers:` and `handlers:` with an offer policy that sends SGA and BINARY.
3. Keep `MIX_ENV=test` able to boot core without the plugin, via `config/test.exs`.
4. Update the README so the Telnet section says the plugin is on by default and shows how to turn it off. Sibling examples that set `:plugins` keep `:alchemy_telnet`, and those that set `protocol_handlers:` keep `:telnet_baseline`. That includes `apps/alchemy_calendar/README.md` and `apps/alchemy_mssp/README.md`. Those edits are documentation only.

Out of scope:
- `apps/alchemy_telnet/lib/**`. The handler, manifest, and `QMethod` stay as they are. Manifest metadata stays `[]`. The offer is configuration, not a new default inside `init/1`.
- Enabling `:alchemy_eor`, `:alchemy_naws`, `:alchemy_gmcp`, or `:alchemy_mtts`.
- Adding `:alchemy_telnet` to `apps/alchemy_core/mix.exs`. Core must not depend on the plugin.
- `config/runtime.exs`. It already binds port `0` under `:test` and `MUD_PORT` otherwise.
- Login, sessions, and any change to negotiation behaviour for options 0, 3, and 6.
- A hard-coded port. Live TCP tests read `MUD_PORT` or bind port `0`, as the existing listener tests do.

### Verified project facts

Checked on this worktree at `1b35f78`. These describe the current code. They are not proposals.

- **Release.** Root `mix.exs` `releases/0` lists `alchemy_runtime: :permanent`, `alchemy_core: :permanent`, and `alchemy_web: :load`. `:alchemy_telnet` is absent. `apps/alchemy_telnet/mix.exs` has no `mod:`; its application env sets `plugin_manifest: AlchemyTelnet.Manifest`.
- **Plugin load.** `AlchemyCore.PluginLoader.load/1` calls `Application.load/1` and treats `{:error, {:already_loaded, _}}` as success. It does not call `Application.ensure_all_started/1`. `AlchemyCore.PluginSupervisor` passes `Application.get_env(:alchemy_runtime, :plugins, [])` to that loader before `AlchemyCore.TcpListener` starts.
- **Config today.** `config/config.exs` sets `:plugins` to `[]`, `protocol_handlers:` to `[]`, and `handlers:` to `[]`. It does not call `import_config`. There is no `config/test.exs`, `config/dev.exs`, or `config/prod.exs`. `config/runtime.exs` sets the listener port and the repo; it does not set plugins or handlers.
- **Config merge (Elixir 1.20.5 `Config.__merge__/2`).** A list of `{module, opts}` tuples is a keyword list, and so is `[]`. Merging `handlers: [{Module, opts}]` with a later `handlers: []` keeps the old tuple. A list of maps is not a keyword, so a later `handlers: []` replaces it. A list of atoms (`[:alchemy_telnet]`, `[:telnet_baseline]`) is not a keyword, so `[]` replaces it.
- **Listener assembly.** `AlchemyCore.TcpListener.prepare_connection/1` resolves each `protocol_handlers:` key to `{module, metadata}` and concatenates `connection[:handlers]`. `validate_owners/1` rejects a repeated option with `{:duplicate_option_owner, option, first, module}`. `:telnet_baseline` resolves to `{AlchemyTelnet.Handler, []}` because the manifest metadata is `[]`. Listing that key and `{AlchemyTelnet.Handler, offer: ...}` together therefore fails on option 0 before the listener opens a port. `handlers: [Line, Line]` in `tcp_listener_config_test.exs` expects that same error tuple and must keep expecting it.
- **Offer behaviour.** `AlchemyTelnet.Handler.init/1` reads `:offer`, default `[]`. A legal entry is `{:will | :do, 0 | 3}`; anything else raises. `{:will, 3}` then `{:will, 0}` asks `QMethod.request/4` to enable `:us` for 3 and then for 0, so the first bytes are `IAC WILL 3` (`<<255, 251, 3>>`) followed by `IAC WILL 0` (`<<255, 251, 0>>`). `init/1` does not notify. `negotiate/2` does, with `{:alchemy_telnet, :negotiated, event, q_state}`. A `DO` that completes an outstanding `:wantyes` sends no second reply and reports `{:yes, :empty}` (`telnet_q_method_simultaneous_offer_test.exs`). The handler does not accept a client `WILL 3` unless it completes the server's own `DO 3`.
- **Tests that encode the empty list.** `apps/alchemy_runtime/test/plugin_list_test.exs` asserts the test env's `:plugins` is `[]`. `apps/alchemy_runtime/test/release_smoke_test.exs` boots the prod release and asserts `result.plugins == []` (line 138) and `plugin_children == 0`. The manifest declares no child specs, so `plugin_children` stays `0` after this change.
- **Ports and the peer.** `AlchemyTelnet.TestPeer.with_live_peer/2` takes a callback of arity 3. It copies application env, deep-merges overrides with the same keyword rule as Config, forces `:plugins` to `[:alchemy_telnet]`, and only then calls `ensure_all_started`. The callback runs after the listener has started. `:peer.start_link/1` uses `connection: :standard_io` and does not distribute the peer. Reviewer run `20261208T171909-reviewer-ebbb7b` reproduced that `send/2` from the peer to a pid on the test node returns and the test process receives nothing. `telnet_live_boot_test.exs` reads `Application.fetch_env!(:alchemy_core, :mud_port)`, asserts it equals `System.fetch_env!("MUD_PORT")`, and binds that port only as a free-port precheck. No test file contains a port number.
- **Core closure.** `apps/alchemy_telnet/test/telnet_registration_test.exs` already walks `alchemy_core.app` and refutes `:alchemy_telnet`. `dependency_graph_test.exs` does not name `:alchemy_telnet`.
- **README.** Line 8 shows `config :alchemy_runtime, :plugins, []`. `### Baseline Telnet options` (line 155) says the plugin is not enabled by default, and lines 181–202 say not to put the registration key and the direct handler in the same connection because validation rejects the duplicate owners.

### Assumptions to verify

- **A1 (Task 2).** `mix release` writes `:plugins` and the TcpListener connection into `_build/prod/rel/alchemy/releases/0.1.0/sys.config` as `{app, env}` tuples that `:file.consult/1` can read. The existing release test already consults `alchemy.rel` in that directory and does not need `DB_PORT`.

### Decision: the release lists `:alchemy_telnet` as `:load`

In root `mix.exs`, the `alchemy:` release applications become:

```elixir
alchemy_runtime: :permanent,
alchemy_core: :permanent,
alchemy_web: :load,
alchemy_telnet: :load
```

`:load` is enough for `PluginLoader`, which only needs `Application.load/1`. It is the mode already used for `:alchemy_web`, another app with a manifest and no `mod:`. The `.rel` entry is `{alchemy_telnet, "0.1.0", :load}`. Core and runtime stay `:permanent`. The `alchemy_plugin_fixture` release is unchanged.

Rejected: `:permanent`. The app starts no processes. A later `mod:` that crashes would take the node down, and the plugin is activated by `PluginSupervisor`, not by the application controller.

Rejected: `:none`. The boot script would not load the app. `Application.load/1` can still find the beams, but `:load` is the mode that makes the app loaded before the runtime reads `:plugin_manifest`.

Rejected: a Mix dependency from `:alchemy_core` to `:alchemy_telnet`. That puts the plugin on core's application closure and breaks S3.

### Decision: the shipped offer is `[{:will, 3}, {:will, 0}]`

The default `handlers:` entry offers SUPPRESS-GO-AHEAD on our side and BINARY on our side, in that order. A connecting client receives exactly `<<255, 251, 3, 255, 251, 0>>` before it sends anything. A later client `DO 3` or `DO 0` completes that offer: no second `WILL`, and `negotiate/2` reports `{:yes, :empty}`.

The handler's own default remains `[]`. A connection that names `:telnet_baseline` and does not overlay `offer:` still makes no unsolicited offers. TIMING-MARK stays unoffered; `init/1` raises on an offer of option 6.

Rejected: `{:do, 3}`. The handler refuses a client `WILL 3` unless it completes the server's own `DO 3`, and the README already says the server does not ask the client to enable option 3.

Rejected: also offering `{:do, 0}` in the default list. `WILL 0` is the server's announcement. `DO 0` would ask the client to send binary. Operators can add it; the README already documents that entry.

Rejected: changing `Handler.init/1` so an omitted `:offer` sends these verbs. Sibling tests and the manifest's empty metadata rely on the empty default.

### Decision: `handlers:` in config is a list of maps, so test config can clear it

`config/config.exs` keeps every current TcpListener key and changes only the plugin list and the two handler fields:

```elixir
config :alchemy_runtime, :plugins, [:alchemy_telnet]

config :alchemy_core, AlchemyCore.TcpListener,
  transport: AlchemyCore.Transport.ThousandIsland,
  transport_options: [send_timeout: 5_000],
  connection: [
    protocol_handlers: [:telnet_baseline],
    handlers: [
      %{module: AlchemyTelnet.Handler, offer: [{:will, 3}, {:will, 0}]}
    ],
    session: AlchemyCore.Session.Noop,
    max_frame_bytes: 4_096,
    oversize_policy: :truncate,
    max_output_queue_bytes: 262_144,
    idle_timeout_ms: 1_800_000,
    negotiation_timeout_ms: 5_000
  ]
```

A one-line comment above `handlers:` states why this is a map: Config deep-merges keyword lists, and `{Module, opts}` is a keyword entry, so `handlers: []` in `config/test.exs` would not remove it.

`config/config.exs` ends with a conditional import. `import_config` raises when the file is missing, and this repo has no `dev.exs` or `prod.exs`:

```elixir
env_config = Path.expand("#{config_env()}.exs", __DIR__)

if File.exists?(env_config) do
  import_config env_config
end
```

`config/test.exs` replaces the three lists and leaves every other connection key in place:

```elixir
import Config

# Replaces the non-keyword lists in config/config.exs. Core tests boot
# without :alchemy_telnet. Dev and prod keep the default.
config :alchemy_runtime, :plugins, []

config :alchemy_core, AlchemyCore.TcpListener,
  connection: [
    protocol_handlers: [],
    handlers: []
  ]
```

Rejected: `handlers: [{AlchemyTelnet.Handler, offer: ...}]` in `config.exs`. Verified on Elixir 1.20.5: a later `handlers: []` keeps that tuple, so test runs would still construct `AlchemyTelnet.Handler`.

Rejected: unconditional `import_config "#{config_env()}.exs"`. `MIX_ENV=prod` and `MIX_ENV=dev` would require empty files this repo does not have.

Rejected: clearing the handler from `config/runtime.exs` or `test_helper.exs`. The QA plan and the operator docs both point at test config, and `runtime.exs` is the wrong file for a plugin list.

### Decision: a direct handler overlays the registered module instead of adding a second owner

`prepare_connection/1` gains a normalize-and-overlay step before `Connection.validate_opts/1` and `validate_owners/1`.

Normalize each `handlers:` entry:
- an atom module stays an atom;
- `{module, opts}` with a keyword `opts` stays that pair;
- `%{module: module}` becomes `{module, opts}` where `opts` is the map without `:module` (`Map.to_list/1`).

Any other shape is `{:error, {:invalid_protocol_handler, spec}}`, the error `validate_owners/1` already uses for a module that does not export `options/0`.

Overlay, without changing the `handlers: [Line, Line]` failure:
- Start from the resolved `protocol_handlers:` list.
- For a direct `{module, opts}` whose module is already in that list, `Keyword.merge(metadata, opts)` replaces that entry. Direct opts win. Do not append a second entry.
- Every other direct spec is appended, including a second `{Line, _}` or a bare `Line`. `validate_owners/1` then reports `{:duplicate_option_owner, option, first, module}` exactly as it does today.

For the shipped config the result is one entry, `{AlchemyTelnet.Handler, [offer: [{:will, 3}, {:will, 0}]]}`. `init/1` sees `:offer`. A test override may also merge `notify:`.

Rejected: leaving concatenation unchanged. The listener would refuse to boot, and `release_smoke_test.exs`'s `listener_alive` check would fail.

Rejected: shipping only `protocol_handlers: [:telnet_baseline]`. Metadata is `[]`, so the client would see no offer. The QA plan requires the direct `handlers:` options so `offer:` takes effect.

Rejected: putting the offer only in manifest metadata. `notify:` could not be set per environment, and `handlers:` would not carry the policy S2 and S4 check.

### Decision: S2 re-applies the committed connection on the peer

`config/test.exs` strips the plugin before any test runs, and `TestPeer` copies that env. S2 must not treat the test process's application env as the default. It asserts the snippets in `config/config.exs`, then passes the same connection and `port:` as the peer override. The live `notify:` pid is the collector from the next decision, not `self()`. `TestPeer` still forces `:plugins` to `[:alchemy_telnet]`, which is the committed list.

Rejected: booting S2 under `MIX_ENV=prod`. The QA plan names the existing peer fixture, and the runtime smoke test already boots the prod release.

### Decision: live notify is a process on the peer, read back with `:peer.call`

`AlchemyTelnet.Handler.negotiate/2` does `send(state.notify, {:alchemy_telnet, :negotiated, event, q_state})` on the connection's node. `init/1` does not send. The live listener runs inside the peer, and that peer has no distribution, so `notify:` has to be a pid that lives on the peer. The test reads the recorded messages back through `:peer.call/4`, which already returns ordinary terms to the parent. The parent never `send`s to the collector pid.

Task 1 adds `AlchemyTelnet.NotifyCollector` in `apps/alchemy_telnet/test/support/notify_collector.ex` (compiled via the existing `elixirc_paths(:test)`, so the peer's `-pa` path can load it):

```elixir
def start do
  spawn(fn -> loop([]) end)
end

def messages(pid) when is_pid(pid) do
  ref = make_ref()
  send(pid, {:snapshot, self(), ref})

  receive do
    {^ref, messages} -> messages
  after
    1_000 -> exit(:notify_collector_silent)
  end
end
```

`loop/1` treats `{:snapshot, from, ref}` as a control message and replies with the recorded list in arrival order. Every other message, including `{:alchemy_telnet, :negotiated, _, _}`, is appended. `start/0` returns the pid. That pid is the `notify:` value.

`with_live_peer/2` applies overrides and starts the listener before its callback. `TcpListener.start_link/1` copies the handler opts in `prepare_connection/1` and the transport keeps that copy, so a `notify:` written after `ensure_all_started` never reaches `Handler.init/1`. Starting the collector inside the callback is too late. Task 1 adds `AlchemyTelnet.TestPeer.with_collected_peer/2` beside the existing function. It keeps `with_live_peer/2` unchanged for `telnet_live_boot_test.exs`. The new function does the same boot, with two extra steps after the caller's overrides and before `ensure_all_started`:

1. `collector = :peer.call(peer, AlchemyTelnet.NotifyCollector, :start, [])`.
2. On the peer, write `notify: collector` onto the `%{module: AlchemyTelnet.Handler}` map already in the TcpListener connection. Do that with `:peer.call`, so the pid is stored in the peer's application env and is never used as a remote target.

The callback is `fn peer, result, listener, collector -> ... end`. After the wire checks, the test asserts:

```elixir
assert :peer.call(peer, AlchemyTelnet.NotifyCollector, :messages, [collector]) == [
         {:alchemy_telnet, :negotiated, {:do, 3}, {:yes, :empty}},
         {:alchemy_telnet, :negotiated, {:do, 0}, {:yes, :empty}}
       ]
```

The unsolicited `WILL`s are absent from that list, because `init/1` does not notify. `:peer.stop/1` still tears the collector down with the peer.

The in-process `TestPipeline` half is a different VM. It keeps `notify: self()` and `assert_receive`.

Rejected: `notify: self()` from the test process. The reviewer reproduced that the peer's send succeeds and the parent mailbox stays empty.

Rejected: turning the peer into a distributed node so the parent pid would work. The existing fixture uses `:standard_io` so the peer dies with the test and needs no node name.

Rejected: dropping the live notification assertion and keeping only the `TestPipeline` half. That half never goes through `TcpListener`'s overlay, so it does not show that the merged `notify:` is the pid the listener actually called.

### Decision: disabling the plugin clears the list and both handler fields

The README tells an operator to set all three, together:

```elixir
config :alchemy_runtime, :plugins, []

config :alchemy_core, AlchemyCore.TcpListener,
  connection: [
    protocol_handlers: [],
    handlers: []
  ]
```

Leaving `:telnet_baseline` in `protocol_handlers:` after removing the plugin makes startup fail with `{:missing_protocol_handler, :telnet_baseline}`. Leaving the map in `handlers:` would still start `AlchemyTelnet.Handler` from the beams. The opening README bullet that shows the committed plugin list changes from `[]` to `[:alchemy_telnet]` and points at that opt-out. EOR, NAWS, GMCP, MTTS, MXP, and the web health plugin stay off by default. Their examples are kept consistent with the default by the next decision.

Rejected: documenting only `plugins: []`. The listener would still resolve `:telnet_baseline` or still construct the handler.

### Decision: sibling plugin examples keep the default telnet plugin

A later `config :alchemy_runtime, :plugins, some_list` replaces the committed list. The value is a list of atoms, which Config does not merge. The same is true of `protocol_handlers:`. An example that shows only the sibling therefore drops `:alchemy_telnet` and `:telnet_baseline` from a release that followed it. PR #78 bounced on that: README examples merged from main (web health, MXP) set `:plugins` without `:alchemy_telnet`.

Task 2 keeps `:alchemy_telnet` in every sibling `:plugins` example in `README.md`: EOR, NAWS, GMCP, MTTS, MXP, web health, and the custom `[:my_plugin]` example. Where one of those examples has a `protocol_handlers:` list, that list also keeps `:telnet_baseline`. The Plugins section says that setting the list replaces the default, so the reader knows to keep `:alchemy_telnet` when adding a plugin. The custom registration example in the Telnet walkthrough uses `metadata: []`, matching `AlchemyTelnet.Manifest` and the keyword list the listener passes to `init/1`.

`apps/alchemy_calendar/README.md` and `apps/alchemy_mssp/README.md` get the same plugin-list fix. The MSSP example also keeps `:telnet_baseline` in its `protocol_handlers:` list. Neither app is added to `config/config.exs` or the release.

This is documentation only. S4 still checks the Telnet section and the opening bullet. Review covers the sibling examples. Do not add a QA scenario.

Rejected: leaving the sibling examples as lists that omit `:alchemy_telnet`. Copying one would turn off the default the release just shipped.

Rejected: calling those README edits out of scope. The second bounce of PR #78 was that they sat outside Task 2's old "Telnet section only" limit. They are the fix for the first bounce.

### Invariants

- Under `apps/alchemy_telnet/lib/**`, nothing changes. `options/0` stays `[0, 3, 6]`. The empty `:offer` default stays.
- `apps/alchemy_core/mix.exs` does not gain a dependency. The transitive `:applications` closure of `ebin/alchemy_core.app` does not contain `:alchemy_telnet`.
- `tcp_listener_config_test.exs` still sees `{:error, {:duplicate_option_owner, 230, Line, Line}}` and no listener process.
- `plugin_list_test.exs` stays green because `config/test.exs` sets `:plugins` to `[]`. Do not edit that file, and do not make it read `config/config.exs`.
- `release_smoke_test.exs` is the one existing test that boots the prod release and asserts an empty plugin list. Task 2 updates that assertion to `[:alchemy_telnet]`, updates the test name and the comment that say "empty plugin list", and leaves `plugin_children == 0`, `listener_alive`, and the TCP connect/close as they are. The server will write the six offer bytes; the smoke test does not read them.
- No file contains a numeric port. S2 uses the `telnet_live_boot_test.exs` precheck.
- The existing release test `alchemy release loads alchemy_web and keeps core and runtime permanent` keeps every assertion.

### Commands and setup

From the umbrella root, the only setup step is `mix deps.get`. Tests that boot `:alchemy_core` or the release use `DB_PORT` and `MUD_PORT` already required by the suite (`.env.worktree` when it is present). Do not add a seed, an account, or a setup script.

After Task 2:

1. `mix deps.get`
2. `mix test apps/alchemy_core/test/release_applications_test.exs apps/alchemy_core/test/plugin_test_config_test.exs apps/alchemy_core/test/readme_telnet_defaults_test.exs apps/alchemy_telnet/test/telnet_default_boot_test.exs`
3. `mix test`
4. `MIX_ENV=test mix compile --warnings-as-errors`
5. `mix format --check-formatted`

S1 may write `_build/prod`. Do not point it at a live database.

## Waves

Two waves. Task 1 writes the four failing tests. Task 2 makes them pass and updates the one existing prod-release assertion that encodes the old empty plugin list.

### Task 1. Write failing tests for S1–S4
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/release_applications_test.exs, apps/alchemy_core/test/plugin_test_config_test.exs, apps/alchemy_core/test/readme_telnet_defaults_test.exs, apps/alchemy_telnet/test/telnet_default_boot_test.exs, apps/alchemy_telnet/test/support/notify_collector.ex, apps/alchemy_telnet/test/support/test_peer.ex
**Covers:** S1, S2, S3, S4

Add tests only. Do not edit `mix.exs`, `config/**`, `README.md`, `tcp_listener.ex`, or `apps/alchemy_telnet/lib/**`.

In `release_applications_test.exs`, move the existing `mix release alchemy --overwrite` into `setup_all` and keep the current web/core/runtime assertions in `alchemy release loads alchemy_web and keeps core and runtime permanent`. Add `alchemy release includes alchemy_telnet and keeps core/runtime permanent`, using the same build:
- `modes[:alchemy_telnet] == :load`
- `modes[:alchemy_core] == :permanent` and `modes[:alchemy_runtime] == :permanent`
- consult `sys.config` beside `alchemy.rel` and assert `:alchemy_runtime`'s `:plugins` is exactly `[:alchemy_telnet]`
- assert that file's `AlchemyCore.TcpListener` connection includes `protocol_handlers: [:telnet_baseline]` and a handler for `AlchemyTelnet.Handler` whose offer is `[{:will, 3}, {:will, 0}]`

This test fails today because the `.rel` has no `:alchemy_telnet` entry.

`plugin_test_config_test.exs`, test `test config keeps core plugin list independent of alchemy_telnet`, `async: false`:
- `config/config.exs` contains `config :alchemy_runtime, :plugins, [:alchemy_telnet]`, `protocol_handlers: [:telnet_baseline]`, and `%{module: AlchemyTelnet.Handler, offer: [{:will, 3}, {:will, 0}]}`
- `config/test.exs` exists and contains `config :alchemy_runtime, :plugins, []`, `protocol_handlers: []`, and `handlers: []`
- `Application.fetch_env!(:alchemy_runtime, :plugins)` does not include `:alchemy_telnet`
- the TcpListener `:connection` in the test env does not include `:telnet_baseline` or `AlchemyTelnet.Handler`
- `AlchemyCore.Supervisor` is running
- `PluginLoader.load/1` on that plugin list returns `{:ok, snapshot}` whose `ids` do not include `:telnet`
- the `:applications` closure of `ebin/alchemy_core.app`, walked the way `telnet_registration_test.exs` walks it, does not include `:alchemy_telnet`

The file assertions fail today. Do not assert that the `:alchemy_telnet` beam is absent, and do not assert `PluginRegistry` is empty: other tests load plugins in this VM.

`readme_telnet_defaults_test.exs`, test `documents default enablement and opt-out`. Read `README.md`. In the span from `### Baseline Telnet options` through the following `### ` heading, assert all of these:
- it contains `enabled by default`
- it contains `config :alchemy_runtime, :plugins, [:alchemy_telnet]`
- it contains `protocol_handlers: [:telnet_baseline]`
- it contains `%{module: AlchemyTelnet.Handler, offer: [{:will, 3}, {:will, 0}]}`
- it contains a disable example with `config :alchemy_runtime, :plugins, []`, `protocol_handlers: []`, and `handlers: []`
- it does not contain `not enabled by default`
- it does not contain `Do not configure the key and direct handler together`

Also assert the opening runtime bullet contains `config :alchemy_runtime, :plugins, [:alchemy_telnet]`. This fails today.

`telnet_default_boot_test.exs`, test `default listener loads telnet_baseline and negotiates configured offers`, `async: false`. No port number appears in the file.
1. Assert `config/config.exs` contains the same three snippets as S3.
2. Read `mud_port` with `Application.fetch_env!(:alchemy_core, :mud_port)` and assert it equals `String.to_integer(System.fetch_env!("MUD_PORT"))`. Precheck by binding and closing that port, as `telnet_live_boot_test.exs` does.
3. In-process, `AlchemyCore.TestPipeline.open/2` with `handlers: [{AlchemyTelnet.Handler, offer: [{:will, 3}, {:will, 0}], notify: self()}]`. The first bytes are exactly `<<255, 251, 3, 255, 251, 0>>`. Then send `<<255, 253, 3>>` and assert no further bytes within 200 ms and `assert_receive {:alchemy_telnet, :negotiated, {:do, 3}, {:yes, :empty}}`. Then send `<<255, 253, 0>>` and assert the same for `{:do, 0}`.
4. `AlchemyTelnet.TestPeer.with_collected_peer/2` with the listener override `port: mud_port` and `connection: [protocol_handlers: [:telnet_baseline], handlers: [%{module: AlchemyTelnet.Handler, offer: [{:will, 3}, {:will, 0}]}]]`. The helper starts `NotifyCollector` on the peer and sets `notify:` before `ensure_all_started`, as specified in the collector decision. Do not pass `notify: self()`. Assert `{:ok, _}` and a listener pid. Over `:gen_tcp` to `127.0.0.1` on `mud_port`, assert the same six bytes and the same silence after each client `DO`. Then assert `:peer.call(peer, AlchemyTelnet.NotifyCollector, :messages, [collector])` equals `[{:alchemy_telnet, :negotiated, {:do, 3}, {:yes, :empty}}, {:alchemy_telnet, :negotiated, {:do, 0}, {:yes, :empty}}]`. Close the socket in an `after` inside the callback. The helper stops the peer, and the collector stops with it.

Step 4 fails today: the listener returns `{:duplicate_option_owner, 0, AlchemyTelnet.Handler, AlchemyTelnet.Handler}` before it binds. The source assertions fail before that. The test must configure both keys. A pipeline-only test would pass against the current handler and would not cover the listener. `with_live_peer/2` stays as it is; `telnet_live_boot_test.exs` keeps calling it.

Finish with `MIX_ENV=test mix compile --warnings-as-errors` passing and all four new tests failing on the missing release entry, the missing config, the current README, or the duplicate owner. A compile error or a typo is not the expected failure. Do not weaken `alchemy release loads alchemy_web and keeps core and runtime permanent`.

### Task 2. Ship the plugin, the default offer, and the opt-out
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** mix.exs, config/config.exs, config/test.exs, apps/alchemy_core/lib/alchemy_core/tcp_listener.ex, apps/alchemy_runtime/test/release_smoke_test.exs, README.md, apps/alchemy_calendar/README.md, apps/alchemy_mssp/README.md
**Covers:** S1, S2, S3, S4

Implement the decisions above. Do not edit the four test files from Task 1, `notify_collector.ex`, `test_peer.ex`, `plugin_list_test.exs`, `config/runtime.exs`, `apps/alchemy_core/mix.exs`, or `apps/alchemy_telnet/lib/**`.

- **`mix.exs`:** add `alchemy_telnet: :load` to the `alchemy` release only.
- **`config/config.exs` and `config/test.exs`:** the snippets in the config decision, including the conditional import and the comment on the map.
- **`tcp_listener.ex`:** normalize and overlay as specified. A short comment at the overlay says a direct `{module, opts}` supplies `offer:` and `notify:` for a module already resolved from `protocol_handlers:` and must not be appended. Leave `validate_owners/1` and the `Line`/`Line` error path in place.
- **`release_smoke_test.exs`:** assert `result.plugins == [:alchemy_telnet]`. Rename the test and the file comment so they no longer say the plugin list is empty. Leave the rest of the inspect map and the connect/close alone.
- **`README.md`, `apps/alchemy_calendar/README.md`, and `apps/alchemy_mssp/README.md`:** follow "Decision: sibling plugin examples keep the default telnet plugin". In the root README, also update line 8 and `### Baseline Telnet options` through the paragraph that currently forbids combining the key and the direct handler (today lines 155–202). Keep the QMethod sibling paragraph. The baseline section must:
  - say the plugin is enabled by default in the `alchemy` release;
  - show the `config.exs` plugin list, `protocol_handlers: [:telnet_baseline]`, and the map with `offer: [{:will, 3}, {:will, 0}]`;
  - say those two `WILL`s are the first bytes a client receives, and that a matching `DO` settles without a second `WILL`;
  - keep the existing reply rules for a handler whose `:offer` is empty (`DO 0` → `WILL 0`, `DO 3` → `WILL 3`, refused `WILL 3` and `WILL 6`, TIMING-MARK `WILL 6` then `WONT 6`);
  - say the registration metadata is still `[]`, and the map is merged onto that registration rather than registered as a second owner;
  - show the three-field opt-out and say that clearing only `:plugins` leaves the listener unable to start;
  - keep `offer:`'s legal entries and `notify:` as they are documented today.

  The opening bullet shows `config :alchemy_runtime, :plugins, [:alchemy_telnet]` and points at the Telnet section for the opt-out.

Gate: S1–S4 green, `plugin_list_test.exs` green, `tcp_listener_config_test.exs` green, `release_smoke_test.exs` green, and the full `mix test` green. Then `MIX_ENV=test mix compile --warnings-as-errors` and `mix format --check-formatted`. A failing S2 is an overlay or offer-order bug, not a reason to accept a second `WILL` or to drop `protocol_handlers:`.

## Risks

- **Keyword-shaped `handlers:`.** If a later edit changes the map back into `{AlchemyTelnet.Handler, opts}`, `config/test.exs`'s `handlers: []` silently keeps the handler and core tests start requiring the plugin. S3 locks the map snippet and the empty test list.
- **Prod smoke test.** It is the only existing boot of the default release. Forgetting its `plugins` assertion leaves the suite red; loosening `listener_alive` would hide a bad overlay.
- **Duplicate owner.** Appending the direct handler instead of merging it reproduces today's `{:duplicate_option_owner, 0, ...}` and the release listener never opens.
- **Partial opt-out.** Removing the plugin and leaving `:telnet_baseline` fails startup closed, which is safe, but the README has to say so or operators will follow a broken recipe.
- **Port contention.** S2 binds `MUD_PORT`, as do `telnet_live_boot_test.exs` and the runtime smoke test. S2 is `async: false` and prechecks the port. The smoke test lives in another app. Do not hard-code a fallback port.
- **Collector timing.** `prepare_connection/1` copies handler opts when the listener starts. Creating the collector inside the callback, or pointing `notify:` at the test process, records nothing. `messages/1` has to run through `:peer.call` on the peer; calling it on the parent addresses a remote pid and hits the same gap. A wrong list with the right wire bytes is a fixture bug, and the assertions stay.

## Unresolved

None. The offer verbs, the `:load` mode, and the map-shaped `handlers:` entry are decided above. Issue #57's body was not available to cross-check; the approved QA plan and the controller brief are the requirement text used here.
