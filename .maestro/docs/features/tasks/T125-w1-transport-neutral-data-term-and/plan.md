# Plan: W1 — Transport-neutral data term and package registry
**Status:** Draft
**Task:** T125 W1 — Transport-neutral data term and package registry (#125)
**PRD:** GitHub issue #125@2dc05ff

## Global constraints

Source of truth: [issue #125](https://github.com/fugufish/alchemy-mud/issues/125), [architecture proposal on #25, sections 4 and 7](https://github.com/fugufish/alchemy-mud/issues/25#issuecomment-7566694537), and the approved `qa-plan.md` at commit `37eb053`. S1–S9 are automated. S10 is a manual README check. The change is not user-facing, so sign-off needs no seed data, accounts, flags, extra services or stubs.

- **One name validator.** The dotted-ASCII GMCP outbound rule moves into core as `Alchemy.Data.valid_name?/1`. `AlchemyGmcp.Message.valid_outbound_name?/1` delegates to it, and the GMCP `Core.Supports` package check delegates to `Alchemy.Data.valid_package?/1`. `alchemy_gmcp` depends on `alchemy_core`, not the other way round, so the rule cannot stay in `alchemy_gmcp`. No second regex may exist.
- **Unclaimed is silent and successful.** A `{:data, name, payload}` term that no handler claims returns `:ok` from `push/2` and writes no bytes. Unclaimed `{:data, _, _}` must not raise, error, or log at warning level.
- **Duplicate-key order is preserved.** The existing generic `{:duplicate_key, type}` check runs before the new cross-owner package conflict check. The registration key `{owner, name}` makes a same-owner repeat a duplicate key (S7) and a cross-owner repeat a package conflict (S3), so neither check can mask the other.
- **Boot-time only.** `:data_packages` is validated by `PluginLoader.load/1` before any listener opens. W1 never calls the snapshot MFA, has no runtime mutation, and needs no migration or persistent storage.
- **Coordination with T105/T85.** The sibling branches add `active/1` and doc lines to `apps/alchemy_core/lib/alchemy_core/plugin_registry.ex`, and T105 also touches `plugin_supervisor.ex`. This plan changes **neither file**. `PluginRegistry.all(:data_packages)` and `fetch/2` work without changes once the type is in `Registration.types/0`. Loader changes stay additive: one new step in the `load/1` `with` chain, new validation clauses, and new `Error.message/1` clauses.
- **Tests first.** Task 1 writes failing tests for S1–S9 and touches no production code. Tests must reach not-yet-existing modules (`Alchemy.Data`) through `Module.concat`/`apply`, as `gmcp_send_test.exs` does, so one missing module does not stop the other scenarios from compiling. Listener checks read the assigned `MUD_PORT`; nothing hard-codes a port.
- `mix test` from the umbrella root must pass at the end.

### Verified project facts

- `apps/alchemy_core/lib/alchemy/outbound.ex` declares `@callback push(pid(), {:text, String.t()})`. `AlchemyCore.Connection.push/2` implements it with a `term()` spec and passes the message through `encode/2` over the handler list. An unclaimed `{:text,_}` or `{:prompt,_}` is NVT-escaped. Any other unclaimed term is dropped with `Logger.warning("dropping output no protocol handler encodes: …")`, and the call returns `:ok`.
- `apps/alchemy_core/lib/alchemy_core/notifier/delivery.ex` has `presentation_frame(%{"text" => text})` → `{:ok, {:text, text}}`, and `{:error, :unsupported_presentation}` for anything else. Its output goes to `module.push(pid, frame)` for the bound receiver.
- `AlchemyGmcp.Handler.encode/2` claims only `{:alchemy_gmcp, :send, body}`. It writes `IAC SB 201 … IAC SE` when the local side is `{:yes, _}` and returns `{:ok, [], state}` otherwise. Every other term is `:pass`. Supports are kept in `state.supports` as downcased keys and cleared on `DONT 201`. `AlchemyGmcp.Message.supported?/2` matches any leading dot-prefix, so `"Room.Info"` is covered by `"room"`. `AlchemyGmcp.Outbound.build/2` validates the name and JSON-encodes the payload without raising.
- `AlchemyGmcp.Message` holds `@outbound_name` (`segment ("." segment)+`, with `segment = [A-Za-z][A-Za-z0-9_]*`) and `@package` (the same segment, one or more segments).
- `Alchemy.Plugin.Registration.types/0` lists seven types. `PluginLoader.load/1` runs `reject_duplicate_keys/1` on `{type, key}` and reports `[first_owner, second_owner]` with `key`. A failed load aborts `PluginSupervisor.init/1` before the registry table or the `TcpListener` exists.
- `apps/alchemy_core/test/support/fixture_plugins.ex` (`TestFixtures.manifest/2`, `registration/5`) and `apps/alchemy_core/test/support/plugin_startup.ex` (`TestPluginStartup.with_peer/4`) are the established loader and boot seams. `apps/alchemy_gmcp/test/support/gmcp_wire.ex` provides `open_enabled/1`, `conn/1`, `sb/1`, `recv_exact/2` and `no_bytes/1`.

### Decisions

- **Shared contract module `Alchemy.Data`** (`apps/alchemy_core/lib/alchemy/data.ex`): `@type t :: {:data, name :: String.t(), payload :: term()}`, `valid_name?/1` (the GMCP outbound rule, at least two segments, as in `"Room.Info"`) and `valid_package?/1` (the same segment grammar with one or more segments, as in `"Room"` or `"Char.Skills"`). Both reject non-binaries, non-UTF-8 and non-ASCII input. *Rejected:* a core copy of the regex beside the GMCP one, because the two would drift (QA risk "name validation scope").
- **Registration shape.** `%Registration{type: :data_packages, key: {owner, name}, owner: owner, module: snapshot_module, metadata: %{name: name, version: pos_integer, snapshot: {module, atom}}}`. `metadata` may also carry `owner:` because the issue spells the entry `%{name, version, owner, snapshot}`. When present it must equal the manifest ID. Any other metadata key is rejected, as for entity types. The snapshot module must be loaded and export `fun/1`. W1 only checks the export, and W8/W9 define the argument. Failures are `%Error{reason: {:invalid_data_package, detail}, plugins: [owner], key: registration.key}`, with `detail` one of `{:invalid_key, key}`, `{:invalid_name, name}`, `{:invalid_version, v}`, `{:invalid_snapshot, term}`, `{:snapshot_not_exported, {m, f, 1}}`, `{:owner_mismatch, owner}`, `{:unknown_metadata_key, k}` or `{:invalid_metadata, term}`. The key must be exactly `{manifest_id, metadata.name}`. *Rejected:* key = package name alone. A cross-owner repeat would then surface as `{:duplicate_key, :data_packages}` and could never produce the required `{:data_package_conflict, …}`.
- **Same-owner vs cross-owner duplicates.** A same-owner repeat has an identical `{owner, name}` key, so the existing check reports `%Error{reason: {:duplicate_key, :data_packages}, plugins: [owner, owner], key: {owner, "Room"}}` (S7). A cross-owner repeat has distinct keys and passes that check. A new `reject_data_package_conflicts/1` step, placed right after `reject_duplicate_keys/1`, then groups packages by **downcased** name, because GMCP supports compare case-insensitively. For the first group with more than one owner it returns `%Error{reason: {:data_package_conflict, name, owners}, plugins: owners, key: name}`. `owners` is in load (dependency) order, and `name` is the spelling the first registrant used. There is no override mechanism. *Rejected:* `requires`-based overrides like #86 verbs. No AC asks for them, and a single publisher per package is the point of the design.
- **Notifier presentation payload shape.** `%{"package" => name, "data" => data}` (JSON, string keys) becomes `{:ok, {:data, name, data}}` when `Alchemy.Data.valid_name?(name)` holds and the `"data"` key is present. Any JSON value is allowed, including `null`. The existing `"text"` clause is matched first. Any other shape, including an invalid name or a missing `"data"`, still returns `{:error, :unsupported_presentation}`. `"package"` follows the approved QA plan's example and the envelope's `"p"` field. Here it carries the full message name (`"Room.Info"`), not the bare package.
- **GMCP claim rule.** `encode({:data, name, payload}, state)` returns `{:ok, Encoder.command(:subnegotiation, {201, body}), state}` only when all of these hold: the local side is `{:yes, _}`, `Message.supported?(state.supports, name)` is true when read **at encode time**, and `AlchemyGmcp.Outbound.build(name, payload)` returns `{:ok, body}`. Otherwise it returns `:pass`. Because supports are read per push, S9 holds without any cache. W1 checks only that the package is present, whatever the client's version. Picking the highest common version is deferred to the package publishers (W9). *Rejected:* returning `{:ok, [], state}` when the term is unsupported, as `{:alchemy_gmcp, :send, _}` does. That would claim the term and hide it from other handlers and transports.
- **Connection drop for unclaimed data.** `AlchemyCore.Connection.encode/2` gets an explicit `{nil, {:data, _, _}}` branch that drops the term without the warning, at most `Logger.debug`. Unsupported packages are the normal case, and W9 would otherwise log on every push to every non-GMCP client.
- **No registry or supervisor change.** `PluginRegistry` reads `:data_packages` generically. Enforcing at encode time that a term's package is registered is out of scope for W1.

### Key assumption test

Task 1 includes a loader-level assertion that `PluginLoader.load/1` returns the S3 and S7 errors directly, in addition to the peer boot. This confirms the conflict is detected inside the loader that `Migrator.sources/1` also calls. That is acceptable here because no runtime config can settle a package conflict, unlike #86 verb overrides. Task 3 records this in the loader moduledoc.

## Waves

1. **Wave 1:** Task 1 only. It adds failing tests for S1–S9 and confirms that each fails for the missing behaviour, not for a compile error elsewhere.
2. **Wave 2:** Task 2 only. It adds the core term contract (`Alchemy.Data`, the widened `Alchemy.Outbound`, Notifier presentation, and the Connection drop). Both later tasks depend on `Alchemy.Data`.
3. **Wave 3:** Tasks 3 and 4 in parallel. Their files are disjoint: Task 3 owns the registration type and the loader in `alchemy_core`, and Task 4 owns `alchemy_gmcp`.
4. **Wave 4:** Task 5 writes the README envelope section and docs, then runs the full suite.

### Task 1. Write failing ExUnit coverage for S1–S9
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** `apps/alchemy_gmcp/test/gmcp_data_term_test.exs`, `apps/alchemy_core/test/plugin_loader_data_packages_test.exs`, `apps/alchemy_core/test/notifier_outbound_receiver_test.exs`, `apps/alchemy_core/test/notifier_outbound_frame_test.exs`, `apps/alchemy_core/test/support/fixture_plugins.ex` (data-package fixture manifests and a snapshot module exporting `snapshot/1`)
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9

`gmcp_data_term_test.exs` (S1, S2, S8, S9) uses `AlchemyGmcp.Wire`. Open an enabled wire, send `Core.Supports.Set ["Room 1"]` as an `SB 201` body, then push `{:data, "Room.Info", %{"name" => "Plaza"}}` with `AlchemyCore.Connection.push/2` (the binding's `Alchemy.Outbound` module). S1 asserts `:ok` and exactly `sb(~s(Room.Info {"name":"Plaza"}))`. S2 sets supports without `Room`, and S8 uses a wire with option 201 off (`open/1` with no `DO 201`). Both assert `:ok` and `no_bytes/1`. Each also calls `AlchemyGmcp.Handler.encode/2` directly on a handler state built through `init/1` and `negotiate/2`/`decode/2` and asserts `:pass`. S9 pushes once (bytes arrive), sends `Core.Supports.Remove ["Room"]`, pushes again, and asserts `no_bytes/1`. Add one direct `encode/2` case for an invalid name or unencodable payload returning `:pass`, plus a `capture_log` check that an unclaimed `{:data, …}` push logs no warning.

`plugin_loader_data_packages_test.exs` (S3, S6, S7) uses `TestFixtures.manifest/2` with `:data_packages` registrations keyed `{owner, name}`. S3 uses two owners registering `"Room"` and asserts `PluginLoader.load/1` returns `%Error{reason: {:data_package_conflict, "Room", [a, b]}}`. It also checks that `"room"` against `"Room"` conflicts, then boots with `TestPluginStartup.with_peer/4` on the assigned `MUD_PORT` and asserts that startup fails, there is no listener, and the port gives `:econnrefused`, following `listener_startup_gate_test.exs`. S6 covers a non-ASCII name, an empty segment (`"Room."`), and a bad version or snapshot. Each returns `{:invalid_data_package, detail}` naming the owner and key, and startup fails before the listener. S7 has one owner register `{owner, "Room"}` twice and asserts `{:duplicate_key, :data_packages}` with `plugins: [owner, owner]` and `key: {owner, "Room"}`. It must not be `:data_package_conflict`. Add one positive case where a valid package boots and `PluginRegistry.fetch(:data_packages, {owner, "Room"})` returns it.

`notifier_outbound_receiver_test.exs` (S4): add a case beside the `{:text, _}` cases where an `Alchemy.Outbound` double receives `{:data, "Room.Info", %{…}}` unmodified, called directly. Keep every existing `{:text, _}` case unchanged. `notifier_outbound_frame_test.exs` (S5): `Delivery.deliver/2` on an outbound `:presentation` v1 row with `%{"package" => "Room.Info", "data" => %{…}}` and a bound double receives `{:data, "Room.Info", %{…}}`. Add regressions where `%{"package" => "Room", "data" => 1}` (one segment), `%{"package" => "Room.Info"}` (no `"data"`) and `%{"foo" => 1}` all return `{:error, :unsupported_presentation}`.

Run each file once and confirm the failures are the intended missing behaviour. Do not weaken expectations to make tests pass.

### Task 2. Add the core data term contract
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** Task 1
**Files:** `apps/alchemy_core/lib/alchemy/data.ex`, `apps/alchemy_core/lib/alchemy/outbound.ex`, `apps/alchemy_core/lib/alchemy_core/notifier/delivery.ex`, `apps/alchemy_core/lib/alchemy_core/connection.ex`
**Covers:** S2, S4, S5

Create `Alchemy.Data` with the type, `valid_name?/1` and `valid_package?/1` exactly as in Decisions. Copy the two regexes from `AlchemyGmcp.Message` byte for byte. Task 4 removes the GMCP copies. Widen `Alchemy.Outbound` with `@type frame :: {:text, String.t()} | Alchemy.Data.t()` and `@callback push(pid(), frame())`. Update the moduledoc: receivers must accept both shapes, and a receiver that cannot render a `{:data, …}` frame returns `:ok` and drops it, not an error. Add the `"package"`/`"data"` clause to `Delivery.presentation_frame/1` after the text clause, and update the moduledoc lines that say outbound delivery pushes only `{:text, text}`. In `Connection.encode/2`, add the silent `{nil, {:data, _, _}}` branch before the catch-all warning, and update the `push/2` doc. Make no other change to Connection's queueing or error mapping.

### Task 3. Register and validate `:data_packages` in the loader
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** Task 2
**Files:** `apps/alchemy_core/lib/alchemy/plugin/registration.ex`, `apps/alchemy_core/lib/alchemy/plugin.ex`, `apps/alchemy_core/lib/alchemy_core/plugin_loader.ex`
**Covers:** S3, S6, S7

Add `:data_packages` to `@types` and the `type` typespec, and change "seven" to "eight" in both docs. Add a `## Data packages` section to the `Registration` moduledoc describing the key, metadata and error details from Decisions. In `PluginLoader`, add a `validate_registration/3` clause for `registration.type == :data_packages`, implemented in a private `validate_data_package/2` that uses `Alchemy.Data.valid_package?/1`. Do not add a local regex. After `reject_duplicate_keys/1` in `load/1`, add `reject_data_package_conflicts/1`, implementing the downcased grouping and load-order owners. Add `Error.message/1` clauses for `{:invalid_data_package, detail}` and `{:data_package_conflict, name, owners}`, and update the `Error` moduledoc so `key` is the package name for a conflict and the registration key for an invalid package. Update the `PluginLoader` moduledoc list of rejected cases, noting that `Migrator.sources/1` also sees these errors. Do not touch `plugin_registry.ex` or `plugin_supervisor.ex` (see Global constraints).

### Task 4. Claim `{:data, …}` in the GMCP handler
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** Task 2
**Files:** `apps/alchemy_gmcp/lib/alchemy_gmcp/handler.ex`, `apps/alchemy_gmcp/lib/alchemy_gmcp/message.ex`, `apps/alchemy_gmcp/lib/alchemy_gmcp/outbound.ex`
**Covers:** S1, S2, S8, S9

Replace `Message.valid_outbound_name?/1`'s body and the private `package?/1` with delegation to `Alchemy.Data.valid_name?/1` and `valid_package?/1`, and delete `@outbound_name` and `@package`. Keep the public function and its docs, and point the moduledoc at `Alchemy.Data` as the single rule. Add the `encode({:data, name, payload}, state) when is_binary(name)` clause from Decisions, reusing `AlchemyGmcp.Outbound.build/2` and the existing `Encoder.command/2` path, so `0xFF` doubling is unchanged. Update the `Handler` moduledoc: `encode/2` now also claims a supported `{:data, …}` while 201 is on, and returns `:pass` in every other case. Update the `Outbound` moduledoc reference. The existing `gmcp_send_test.exs` and `gmcp_core_packages_test.exs` must stay green unchanged.

### Task 5. Document envelope v1 and run the full suite
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** Task 3, Task 4
**Files:** `README.md`
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10

Add a `## Structured data (envelope v1)` section near `## Notifier queue`, and cross-link it from `### GMCP` and `## Plugins`. It must state:
- the WebSocket subprotocol `alchemy.v1`;
- the server→client frames `{"t":"text","d":…}`, `{"t":"prompt","d":…}`, `{"t":"data","p":<name>,"d":<payload>}`, `{"t":"input","mode":"secret"}` and `{"t":"error","code":…}`;
- the client→server frames `{"t":"line","d":…}` and `{"t":"data","p":"Core.Supports.Set","d":[…]}`;
- versioning: the envelope version lives in the subprotocol, each package carries an integer version, additive fields are not breaking, and clients ignore unknown fields;
- that `{"t":"data"}` is the web encoding of the `{:data, name, payload}` outbound term, which GMCP encodes as `IAC SB 201 <name> <json> IAC SE`;
- the name rule (`Alchemy.Data.valid_name?/1`), the supports rule (a term is delivered only when the client lists the package, and is otherwise silently dropped), the Notifier `%{"package", "data"}` presentation shape, and the `:data_packages` registration with its conflict and duplicate-key errors.

Mark the web socket encoder as arriving in W2: no `GameSocket` exists yet, so the section must not claim a working endpoint. Then run the S1–S9 test files and `mix test` from the umbrella root. Send any production defect back to the task that owns the file, rerun the affected checks, and finish with a passing full suite. Do not add seed data, accounts or services.
