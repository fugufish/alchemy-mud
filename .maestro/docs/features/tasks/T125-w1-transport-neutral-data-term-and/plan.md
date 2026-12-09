# Plan: W1 — Transport-neutral data term and package registry
**Status:** Approved
**Task:** T125 W1 — Transport-neutral data term and package registry (#125)
**PRD:** GitHub issue #125@2dc05ff

## Global constraints

Source of truth: [issue #125](https://github.com/fugufish/alchemy-mud/issues/125), [architecture proposal on #25, sections 4 and 7](https://github.com/fugufish/alchemy-mud/issues/25#issuecomment-7566694537), and the approved `qa-plan.md` at commit `37eb053`. S1–S9 are automated. S10 is a manual README check. The change is not user-facing, so sign-off needs no seed data, accounts, flags, extra services or stubs.

- **One name validator.** The dotted-ASCII GMCP outbound rule moves into core as `Alchemy.Data.valid_name?/1`. `AlchemyGmcp.Message.valid_outbound_name?/1` delegates to it, and the GMCP `Core.Supports` package check delegates to `Alchemy.Data.valid_package?/1`. `alchemy_gmcp` depends on `alchemy_core`, not the other way round, so the rule cannot stay in `alchemy_gmcp`. No second regex may exist.
- **Unclaimed is silent and successful.** A `{:data, name, payload}` term that no handler claims returns `:ok` from `push/2` and writes no bytes. Unclaimed `{:data, _, _}` must not raise, error, or log at warning level.
- **Duplicate-key order is preserved.** The existing generic `{:duplicate_key, type}` check runs before the new package conflict check. With the registration key `{owner, name}`, an exact same-owner repeat is a duplicate key (S7). A cross-owner repeat, or a same-owner case variant, is a package conflict (S3). Neither check can mask the other.
- **Boot-time only.** `:data_packages` is validated by `PluginLoader.load/1` before any listener opens. W1 never calls the snapshot MFA, has no runtime mutation, and needs no migration or persistent storage.
- **Coordination with T105/T85.** The sibling branches add `active/1` and doc lines to `apps/alchemy_core/lib/alchemy_core/plugin_registry.ex`, and T105 also touches `plugin_supervisor.ex`. This plan changes **neither file**. `PluginRegistry.all(:data_packages)` and `fetch/2` work without changes once the type is in `Registration.types/0`. Loader changes stay additive: one new step in the `load/1` `with` chain, one new `cond` branch with its helper, and new `Error.message/1` clauses.
- **Tests first, and genuinely red.** Task 1 writes tests for S1–S9 that fail on today's code and touches no production code. Several outcomes already hold by accident: an unclaimed push already returns `:ok` with no bytes, and any `:data_packages` manifest already fails boot with `{:invalid_registration_type, :data_packages}`. Each scenario must therefore assert the outcome that tells old and new behaviour apart: the absent warning log (S2, S8), the widened callback typespec (S4), and the exact structured boot reason (S3, S6, S7). Tests must reach not-yet-existing modules (`Alchemy.Data`) through `Module.concat`/`apply`, as `gmcp_send_test.exs` does, so one missing module does not stop the other scenarios from compiling. Listener checks read the assigned `MUD_PORT`; nothing hard-codes a port.
- `mix test` from the umbrella root must pass at the end.

### Verified project facts

- `apps/alchemy_core/lib/alchemy/outbound.ex` declares `@callback push(pid(), {:text, String.t()})`. `AlchemyCore.Connection.push/2` implements it with a `term()` spec and passes the message through `encode/2` over the handler list. An unclaimed `{:text,_}` or `{:prompt,_}` is NVT-escaped. Any other unclaimed term is dropped with `Logger.warning("dropping output no protocol handler encodes: …")`, and the call returns `:ok`.
- `apps/alchemy_core/lib/alchemy_core/notifier/delivery.ex` has `presentation_frame(%{"text" => text})` → `{:ok, {:text, text}}`, and `{:error, :unsupported_presentation}` for anything else. Its output goes to `module.push(pid, frame)` for the bound receiver.
- `AlchemyGmcp.Handler.encode/2` claims only `{:alchemy_gmcp, :send, body}`. It writes `IAC SB 201 … IAC SE` when the local side is `{:yes, _}` and returns `{:ok, [], state}` otherwise. Every other term is `:pass`. Supports are kept in `state.supports` as downcased keys and cleared on `DONT 201`. `AlchemyGmcp.Message.supported?/2` downcases the name with `String.downcase/1` and matches any leading dot-prefix, so `"Room.Info"` is covered by `"room"`. `AlchemyGmcp.Outbound.build/2` validates the name and JSON-encodes the payload without raising.
- `AlchemyGmcp.Message` holds `@outbound_name` (`segment ("." segment)+`, with `segment = [A-Za-z][A-Za-z0-9_]*`) and `@package` (the same segment, one or more segments). The `valid_outbound_name?/1` doc says "one or more dotted ASCII segments", which understates the two-segment minimum.
- `Alchemy.Plugin.Registration.types/0` lists seven types. The same list is hard-coded in `registration.ex` (moduledoc line 5 and the `types/0` doc at line 230), in `plugin.ex` (moduledoc lines 17–19), in `README.md:821-823`, in `apps/alchemy_core/test/plugin_loader_unlisted_test.exs` (`@types`), and in `TestFixtures.Unlisted.keys/0` in `fixture_plugins.ex`.
- `PluginLoader.load/1` runs `reject_duplicate_keys/1` on `{type, key}` and reports `[first_owner, second_owner]` with `key`. `validate_registration/3` is a single `cond`. A failed load aborts `PluginSupervisor.init/1` before the registry table or the `TcpListener` exists. `listener_startup_gate_test.exs:42-48` shows how to match the boot failure reason from `TestPluginStartup.with_peer/4`.
- `apps/alchemy_core/test/support/fixture_plugins.ex` (`TestFixtures.manifest/2`, `registration/5`) and `apps/alchemy_core/test/support/plugin_startup.ex` (`TestPluginStartup.with_peer/4`) are the established loader and boot seams. `apps/alchemy_gmcp/test/support/gmcp_wire.ex` provides `open/1`, `open_enabled/1`, `conn/1`, `sb/1`, `recv_exact/2` and `no_bytes/1`.

### Decisions

- **Shared contract module `Alchemy.Data`** (`apps/alchemy_core/lib/alchemy/data.ex`): `@type t :: {:data, name :: String.t(), payload :: term()}`, `valid_name?/1` (the GMCP outbound rule, at least two segments, as in `"Room.Info"`) and `valid_package?/1` (the same segment grammar with one or more segments, as in `"Room"` or `"Char.Skills"`). Both reject non-binaries, non-UTF-8 and non-ASCII input and never raise. *Rejected:* a core copy of the regex beside the GMCP one, because the two would drift (QA risk "name validation scope").
- **Registration shape.** `%Registration{type: :data_packages, key: {owner, name}, owner: owner, module: snapshot_module, metadata: %{name: name, version: pos_integer, snapshot: {module, atom}}}`. `metadata` may also carry `owner:` because the issue spells the entry `%{name, version, owner, snapshot}`. When present it must equal the manifest ID. Any other metadata key is rejected, as for entity types.

  The snapshot module must load and export `fun/1`. Call `Code.ensure_loaded/1` before `function_exported?/3`, because `function_exported?/3` is false for a module not yet loaded in the boot VM. W1 only checks the export; W8/W9 define the argument.

  Failures are `%Error{reason: {:invalid_data_package, detail}, plugins: [owner], key: registration.key}`. `detail` is one of `{:invalid_key, key}`, `{:invalid_name, name}`, `{:invalid_version, v}`, `{:invalid_snapshot, term}`, `{:snapshot_not_exported, {m, f, 1}}`, `{:owner_mismatch, owner}`, `{:unknown_metadata_key, k}` or `{:invalid_metadata, term}`. The key must be exactly `{manifest_id, metadata.name}`.

  *Rejected:* making the package name alone the key. A cross-owner repeat would then surface as `{:duplicate_key, :data_packages}` and could never produce the required `{:data_package_conflict, …}`.
- **Same-owner vs cross-owner duplicates.**
  - An exact same-owner repeat has an identical `{owner, name}` key. The existing check reports `%Error{reason: {:duplicate_key, :data_packages}, plugins: [owner, owner], key: {owner, "Room"}}` (S7).
  - Every other repeat has distinct keys and passes that check. A new `reject_data_package_conflicts/1` step, placed right after `reject_duplicate_keys/1`, groups only `:data_packages` registrations by **downcased** `metadata.name`, because GMCP supports compare case-insensitively. Any group with **more than one registration** is a conflict, even when every registration has the same owner. For example, `{owner, "Room"}` plus `{owner, "room"}` has distinct keys, slips past the duplicate-key check, and is reported as `{:data_package_conflict, "Room", [owner, owner]}`.
  - The error is `%Error{reason: {:data_package_conflict, name, owners}, plugins: owners, key: name}`. `owners` has one entry per registration, in load (dependency) order, and `name` is spelled as the first registrant spelled it.
  - There is no override mechanism. *Rejected:* `requires`-based overrides like #86 verbs. No AC asks for them, and a single publisher per package is the point of the design.
- **Notifier presentation payload shape.** `%{"package" => name, "data" => data}` (JSON, string keys) becomes `{:ok, {:data, name, data}}` when `Alchemy.Data.valid_name?(name)` holds and the `"data"` key is present. Any JSON value is allowed, including `null`. The existing `"text"` clause is matched first. Any other shape, including an invalid name or a missing `"data"`, still returns `{:error, :unsupported_presentation}`. `"package"` follows the approved QA plan's example and the envelope's `"p"` field. Here it carries the full message name (`"Room.Info"`), not the bare package.
- **GMCP claim rule.** `encode({:data, name, payload}, state)` returns `{:ok, Encoder.command(:subnegotiation, {201, body}), state}` only when all of these hold, checked in this order:
  1. The local side is `{:yes, _}`.
  2. `Alchemy.Data.valid_name?(name)` is true. This must come before the supports check, because `Message.supported?/2` calls `String.downcase/1`, which raises on non-UTF-8 input.
  3. `Message.supported?(state.supports, name)` is true when read **at encode time**.
  4. `AlchemyGmcp.Outbound.build(name, payload)` returns `{:ok, body}`.

  Otherwise it returns `:pass`. Because supports are read per push, S9 holds without any cache. W1 records the client's package version in supports, as today, but checks only that the package is present. It does not negotiate the highest common version; that is deferred to the package publishers (W9), and the README says so. *Rejected:* returning `{:ok, [], state}` when the term is unsupported, as `{:alchemy_gmcp, :send, _}` does. That would claim the term and hide it from other handlers and transports.
- **Connection drop for unclaimed data.** `AlchemyCore.Connection.encode/2` gets an explicit `{nil, {:data, _, _}}` branch that drops the term without the warning, at most `Logger.debug`. Unsupported packages are the normal case, and W9 would otherwise log on every push to every non-GMCP client.
- **No registry or supervisor change.** `PluginRegistry` reads `:data_packages` generically. Enforcing at encode time that a term's package is registered is out of scope for W1.

### Key assumption test

Task 1 asserts the S3, S6 and S7 errors both directly from `PluginLoader.load/1` and from a real peer boot. The direct assertions confirm the conflict is detected inside the loader that `Migrator.sources/1` also calls. That is acceptable here because no runtime config can settle a package conflict, unlike #86 verb overrides. Task 3 records this in the loader moduledoc. `migrator.ex` needs no change.

## Waves

1. **Wave 1:** Task 1 only. It adds failing tests for S1–S9 and confirms that each fails for the missing behaviour, not because something else fails to compile.
2. **Wave 2:** Task 2 only. It adds the core term contract (`Alchemy.Data`, the widened `Alchemy.Outbound`, Notifier presentation, and the Connection drop). Both later tasks depend on `Alchemy.Data`.
3. **Wave 3:** Tasks 3 and 4 in parallel. Their files are disjoint: Task 3 owns the registration type and the loader in `alchemy_core`, and Task 4 owns `alchemy_gmcp`.
4. **Wave 4:** Task 5 writes the README envelope section and docs, then runs the full suite.

### Task 1. Write failing ExUnit coverage for S1–S9
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** `apps/alchemy_gmcp/test/gmcp_data_term_test.exs`, `apps/alchemy_core/test/plugin_loader_data_packages_test.exs`, `apps/alchemy_core/test/notifier_outbound_receiver_test.exs`, `apps/alchemy_core/test/notifier_outbound_frame_test.exs`, `apps/alchemy_core/test/plugin_loader_unlisted_test.exs`, `apps/alchemy_core/test/support/fixture_plugins.ex` (data-package fixture manifests, a snapshot module exporting `snapshot/1`, and the `Unlisted` fixture's type list)
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9

**GMCP (`gmcp_data_term_test.exs`: S1, S2, S8, S9).** Use `AlchemyGmcp.Wire`. Open an enabled wire, send `Core.Supports.Set ["Room 1"]` as an `SB 201` body, then push `{:data, "Room.Info", %{"name" => "Plaza"}}` with `AlchemyCore.Connection.push/2`, the binding's `Alchemy.Outbound` module.
- **S1** asserts `:ok` and exactly `sb(~s(Room.Info {"name":"Plaza"}))`.
- **S2** sets supports without `Room`. **S8** uses a wire with option 201 off (`open/1`, no `DO 201`). Both wrap the push in `ExUnit.CaptureLog.capture_log/1` and assert `:ok`, `no_bytes/1`, and that the log does **not** contain `"dropping output no protocol handler encodes"`. That refutation is what makes them red before Task 2. Each also calls `AlchemyGmcp.Handler.encode/2` directly on a handler state built through `init/1` and `negotiate/2`/`decode/2` and asserts `:pass`.
- **S9** pushes once (bytes arrive), sends `Core.Supports.Remove ["Room"]`, pushes again, and asserts `no_bytes/1` with the same log refutation.
- **Already-green regressions:** add direct `encode/2` cases returning `:pass` for an invalid name, a non-UTF-8 name (`<<"Room.", 0xFF>>`, which must not raise), and an unencodable payload. These already pass today because the current catch-all returns `:pass` for every unknown term. They guard Task 4's new clause, so the rule at the end of this task about rewriting passing tests does not apply to them. Group them in their own `describe "regressions"` block.

**Loader and boot (`plugin_loader_data_packages_test.exs`: S3, S6, S7).** Use `TestFixtures.manifest/2` with `:data_packages` registrations keyed `{owner, name}`. `with_peer` and `TestFixtures.load/1` resolve fixtures by name through `@modules` in `fixture_plugins.ex`. The existing `:a` and `:b` fixtures are taken (`:b` requires `:a`, and both register `:commands`), so add new manifest modules and `@modules` entries, for example:
- `pkg_a` and `pkg_b`, two independent owners that each register `"Room"`;
- `pkg_same`, one owner registering `{:pkg_same, "Room"}` twice;
- `pkg_case`, one owner registering `"Room"` and `"room"`;
- `pkg_invalid_*` variants for S6;
- `pkg_valid`, the positive case.

Add one shared snapshot module exporting `snapshot/1` for them to point at.

Every scenario asserts at two levels:
1. **Directly:** `PluginLoader.load/1` returns `{:error, %AlchemyCore.PluginLoader.Error{reason: …, plugins: …, key: …}}`.
2. **Booted:** call `TestPluginStartup.with_peer/4` with `[{:alchemy_core, AlchemyCore.TcpListener, [port: mud_port]}]` on the assigned `MUD_PORT`, after probing that the port is free. Inside the callback, match the full structured reason as `listener_startup_gate_test.exs:42-48` does, then assert `listener == nil` and that `:gen_tcp.connect` to `mud_port` returns `{:error, :econnrefused}`. Checking only that startup fails is not enough, because today's `{:invalid_registration_type, :data_packages}` already makes boot fail. The match is:

```elixir
{:error, {:alchemy_core, {{:shutdown, {:failed_to_start_child, AlchemyCore.PluginSupervisor,
  {:shutdown, %AlchemyCore.PluginLoader.Error{reason: REASON}}}}, _}}}
```

- **S3:** two owners, `:pkg_a` and `:pkg_b`, both register `"Room"`. `REASON` is `{:data_package_conflict, "Room", [:pkg_a, :pkg_b]}`, with `plugins == [:pkg_a, :pkg_b]` and `key == "Room"`. Add a load-level case where `"room"` and `"Room"` from different owners conflict.
- **S6:** a non-ASCII name, an empty segment (`"Room."`), a bad version, and a bad snapshot each give `REASON = {:invalid_data_package, detail}`, with `plugins: [owner]` and `key: {owner, name}`. The boot match covers at least the non-ASCII name; the rest may assert at load level only.
- **S7:** one owner registers `{owner, "Room"}` twice. `REASON` is `{:duplicate_key, :data_packages}` with `plugins: [owner, owner]` and `key: {owner, "Room"}`, asserted through `with_peer` as well as `load/1`. Refute `:data_package_conflict`. Add a load-level case where one owner registers `{owner, "Room"}` and `{owner, "room"}`, expecting `{:data_package_conflict, "Room", [owner, owner]}`.
- **Positive case:** a valid package boots (`{:ok, _}` and a listener pid). Inside the `with_peer` callback, `:peer.call(peer, AlchemyCore.PluginRegistry, :fetch, [:data_packages, {owner, "Room"}])` returns `{:ok, %Registration{}}` with the expected metadata. Nothing references the snapshot module in the boot VM before the loader runs, so this proves the `Code.ensure_loaded/1` path.

**Type lists.**
- In `plugin_loader_unlisted_test.exs`, append `:data_packages` as the **last** element of `@types`, and assert `@types == Alchemy.Plugin.Registration.types()` so the list cannot drift. That assertion is red until Task 3. Task 3 also appends the type last, so the two lists compare equal in order.
- In `fixture_plugins.ex`, add `data_packages: {:unlisted, "Unlisted"}` as the last entry of `TestFixtures.Unlisted.keys/0`. Adding the key is not enough. `Unlisted.manifest/0` builds every registration with `registration(type, key, :unlisted, __MODULE__)`, which defaults `metadata` to `%{}` (fixture_plugins.ex:324-326). Change that comprehension so the `:data_packages` entry gets valid metadata, `%{name: "Unlisted", version: 1, snapshot: {SnapshotModule, :snapshot}}`, with its module set to that snapshot module, while every other type keeps the default. The fixture then stays valid if any later test loads it.

**Notifier.**
- **S4** (`notifier_outbound_receiver_test.exs`): use `Code.Typespec.fetch_callbacks(Alchemy.Outbound)` to assert that the second argument of the `push/2` callback allows a three-tuple whose first element is the literal `:data`. Walk the typespec AST recursively and expand both kinds of type reference:
- a **local** user type (`{:user_type, _, name, args}`, such as `frame`) resolves through `Code.Typespec.fetch_types(Alchemy.Outbound)`;
- a **remote** type (`{:remote_type, _, [{:atom, _, mod}, {:atom, _, name}, args]}`, such as `Alchemy.Data.t()`) resolves through `Code.Typespec.fetch_types(mod)`, and the walk continues inside that module's definition.

Task 2 defines `frame :: {:text, String.t()} | Alchemy.Data.t()`, so the `:data` tag only appears after following `frame` into `Alchemy.Data.t/0`. Stop when a `{:type, _, :tuple, [{:atom, _, :data} | _]}` node appears. If a module has no typespecs (`fetch_types` returns `:error`, as for `Alchemy.Data` today), or a type was already visited, treat it as not found so the walk ends. Skip built-in remote types such as `String.t()` without failing. This is red today. Keep, as a regression, a direct call that hands an `Alchemy.Outbound` double `{:data, "Room.Info", %{…}}` and checks it arrives unmodified. Leave every existing `{:text, _}` case unchanged.
- **S5** (`notifier_outbound_frame_test.exs`): `Delivery.deliver/2` on an outbound `:presentation` v1 row with `%{"package" => "Room.Info", "data" => %{…}}` and a bound double delivers `{:data, "Room.Info", %{…}}`. Add regressions where `%{"package" => "Room", "data" => 1}` (one segment), `%{"package" => "Room.Info"}` (no `"data"`) and `%{"foo" => 1}` all return `{:error, :unsupported_presentation}`.

Run each file once. Confirm that every S1–S9 scenario test fails for the intended missing behaviour, and list any that pass. If one passes, fix the assertion instead of weakening it. This rule does not apply to tests labelled as already-green regressions: the GMCP `encode/2` cases above, the S4 direct double call, and the S5 `:unsupported_presentation` regressions.

### Task 2. Add the core data term contract
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** Task 1
**Files:** `apps/alchemy_core/lib/alchemy/data.ex`, `apps/alchemy_core/lib/alchemy/outbound.ex`, `apps/alchemy_core/lib/alchemy_core/notifier/delivery.ex`, `apps/alchemy_core/lib/alchemy_core/connection.ex`
**Covers:** S2, S4, S5, S8

- **`Alchemy.Data`.** Create the module with the type, `valid_name?/1` and `valid_package?/1` exactly as in Decisions. Each checks `is_binary/1` and `String.valid?/1` before running its regex. Copy the two regexes from `AlchemyGmcp.Message` byte for byte; Task 4 removes the GMCP copies.
- **`Alchemy.Outbound`.** Widen it with `@type frame :: {:text, String.t()} | Alchemy.Data.t()` and `@callback push(pid(), frame())`. The S4 typespec walk must find the `:data` tuple through that type. Update the moduledoc: receivers must accept both shapes, and a receiver that cannot render a `{:data, …}` frame drops it and returns `:ok`, not an error.
- **Notifier.** Add the `"package"`/`"data"` clause to `Delivery.presentation_frame/1` after the text clause. Update the moduledoc lines that say outbound delivery pushes only `{:text, text}`.
- **`Connection`.** In `Connection.encode/2`, add the silent `{nil, {:data, _, _}}` branch before the catch-all warning, and update the `push/2` doc. Make no other change to Connection's queueing or error mapping.

### Task 3. Register and validate `:data_packages` in the loader
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** Task 2
**Files:** `apps/alchemy_core/lib/alchemy/plugin/registration.ex`, `apps/alchemy_core/lib/alchemy/plugin.ex`, `apps/alchemy_core/lib/alchemy_core/plugin_loader.ex`
**Covers:** S3, S6, S7

**Registration type.**
- In `registration.ex`, append `:data_packages` as the **last** element of `@types` (after `:scheduled_systems`, matching Task 1's test list order) and add it to the `type` typespec. Change "seven" to "eight" in both places it appears (moduledoc line 5 and the `types/0` doc at line 230), and add `:data_packages` to the moduledoc's type list.
- In `plugin.ex`, extend the third hard-coded type list (moduledoc lines 17–19).
- Add a `## Data packages` section to the `Registration` moduledoc covering the key, the metadata and the error details from Decisions.

**Validation.** In `PluginLoader.validate_registration/3`, add a `registration.type == :data_packages ->` branch to the **existing `cond`**, next to the `:components` branch. Do not add a new function clause. The branch calls a private `validate_data_package/2`, which:
- uses `Alchemy.Data.valid_package?/1`, with no local regex;
- checks that the key is exactly `{manifest.id, metadata.name}`;
- checks that `version` is a positive integer;
- checks that the optional `owner` equals `manifest.id`;
- rejects unknown metadata keys;
- validates the snapshot with `Code.ensure_loaded/1` followed by `function_exported?(m, f, 1)`.

**Conflict check.** In `load/1`, add `reject_data_package_conflicts/1` right after `reject_duplicate_keys/1`. It considers **only** `type: :data_packages` registrations, groups them by `String.downcase(registration.metadata.name)`, and treats any group with more than one registration as a conflict, `[owner, owner]` included. Validation has already accepted every name as ASCII, so downcasing is safe. Registrations of other types never take part, even when their keys look alike.

**Errors and docs.**
- Add `Error.message/1` clauses for `{:invalid_data_package, detail}` and `{:data_package_conflict, name, owners}`. The conflict message needs separate wording for the same-owner case.
- Update the `Error` moduledoc: `key` is the package name for a conflict, and the registration key for an invalid package.
- Update the `PluginLoader` moduledoc list of rejected cases, noting that `Migrator.sources/1` sees these errors too. Change no migrator code.

Do not touch `plugin_registry.ex` or `plugin_supervisor.ex` (see Global constraints).

### Task 4. Claim `{:data, …}` in the GMCP handler
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** Task 2
**Files:** `apps/alchemy_gmcp/lib/alchemy_gmcp/handler.ex`, `apps/alchemy_gmcp/lib/alchemy_gmcp/message.ex`, `apps/alchemy_gmcp/lib/alchemy_gmcp/outbound.ex`
**Covers:** S1, S2, S8, S9

**`Message`.**
- Replace the body of `valid_outbound_name?/1` and the private `package?/1` with calls to `Alchemy.Data.valid_name?/1` and `valid_package?/1`. Delete `@outbound_name` and `@package`.
- Keep the public function but fix its doc. It says "one or more dotted ASCII segments", but the rule needs at least two segments (`segment ("." segment)+`). Correct the wording and point the doc at `Alchemy.Data.valid_name?/1` as the single rule. Fix the moduledoc's outbound-name paragraph the same way.

**`Handler`.**
- Add the `encode({:data, name, payload}, state)` clause from Decisions. It runs the checks in the stated order (enabled, `Alchemy.Data.valid_name?/1`, `Message.supported?/2`, `Outbound.build/2`) and returns `:pass` on the first failure, so a non-UTF-8 name never reaches `String.downcase/1`.
- Build the bytes with `AlchemyGmcp.Outbound.build/2` and the existing `Encoder.command/2` path, so `0xFF` doubling is unchanged.
- Update the `Handler` moduledoc: `encode/2` now also claims a supported `{:data, …}` while option 201 is on, and returns `:pass` in every other case.

**`Outbound`.** Update its moduledoc reference to the name rule.

The existing `gmcp_send_test.exs` and `gmcp_core_packages_test.exs` must stay green without changes.

### Task 5. Document envelope v1 and run the full suite
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** Task 3, Task 4
**Files:** `README.md`
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10

In `## Plugins`, extend the sentence listing the supported types (README.md:821-823) to name `:data_packages` and link the new section. Add a `## Structured data (envelope v1)` section near `## Notifier queue`, and cross-link it from `### GMCP`. It must state:
- the WebSocket subprotocol `alchemy.v1`;
- the server→client frames `{"t":"text","d":…}`, `{"t":"prompt","d":…}`, `{"t":"data","p":<name>,"d":<payload>}`, `{"t":"input","mode":"secret"}` and `{"t":"error","code":…}`;
- the client→server frames `{"t":"line","d":…}` and `{"t":"data","p":"Core.Supports.Set","d":[…]}`;
- versioning: the envelope version lives in the subprotocol, each package carries an integer version, additive fields are not breaking, and clients ignore unknown fields;
- that `{"t":"data"}` is the web encoding of the `{:data, name, payload}` outbound term, which GMCP encodes as `IAC SB 201 <name> <json> IAC SE`;
- the name rule (`Alchemy.Data.valid_name?/1`);
- the supports rule: a term is delivered only when the client lists the package, and is otherwise dropped silently. W1 records the client's package version but does not negotiate the highest common version; that comes with the package publishers (W9);
- the Notifier `%{"package", "data"}` presentation shape;
- the `:data_packages` registration with its conflict and duplicate-key errors, including the rule that case-variant names conflict even when they have the same owner.

The section must say that the web socket encoder arrives in W2. No `GameSocket` exists yet, so it must not claim a working endpoint.

Then run the S1–S9 test files and `mix test` from the umbrella root. Send any production defect back to the task that owns the file, rerun the affected checks, and finish with a passing full suite. Do not add seed data, accounts or services.
