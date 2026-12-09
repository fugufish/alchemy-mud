# Plan: Durable entity lifecycle and crash recovery
**Status:** Draft
**Task:** T47 Durable entity lifecycle and crash recovery (#47)
**PRD:** GitHub issue #47@04ad524
**User-visible:** no — all acceptance scenarios exercise core processes, persistence, and telemetry directly.

## Global constraints

Sources: issue #47 and issue #21 sections 3 and 5, supplied by the controller after GitHub DNS failed in this worktree; approved `qa-plan.md` @ `3023bba` (S1–S14); shipped T42 Store, T43 Contents/Branch, T44 Spawn, and current core application code. No task-specific brief, architecture, or UX document exists. The issue and QA plan are requirements; the choices below are implementation decisions. No manual setup assets, test accounts, flags, stubs, or user sign-off are needed.

**Verified project facts:** `Store.save/2` atomically writes dirty durable component rows and increments `entities.lock_version`, clearing dirty keys only on success. `Store.load/3` returns a snapshot including `quarantined_at`. The T42 migration already defines nullable `quarantined_at`; **no migration is needed**. `Spawn.spawn/4` casts before insert, saves inside a transaction, and attaches a durable entity with full `%{id:, type:, components:, parent:}` data before commit. `Branch` stores the original Server spec and reuses it for container restarts. `Server` currently calls the entity module's `init/1` with that original data; its `entity_state` is opaque to core. `Contents.start_child/2` starts and owns child Branches synchronously, and emits `:child_failed` to the container on an unexpected child exit. The top-level application has eleven children; `supervision_order_test.exs` pins their order. The production plugin registry is read-only ETS, keyed by `{registration_type, key}`. Existing DB entity tests use the SQL Sandbox in manual mode and unique entity IDs.

**Assumptions to test early:** Durable entity state follows Spawn's `%{components: %Alchemy.Entity.Components{}}` shape; transient entity modules retain the existing opaque callback contract. A configured world ID identifies one durable, persisted container row, and its `{owner_plugin, type}` pair resolves to a loaded entity-type registration. Unknown *component* schema remains a Store load error, distinct from an unknown entity type. Confirm both assumptions with red tests and the production registration fixture before runtime changes.

**Attach data decision:** Keep T44's full, cast attach data for the first durable Spawn attach. It occurs inside an uncommitted transaction, so a newly started Server cannot load that row through its own DB connection. Pass the already-saved snapshot/version as internal attach context and use it for that first incarnation. On every later durable Server incarnation, including a Server-only restart, replace the stale component payload from `Store.load/3` before calling the entity module's `init/1`. Boot and rehydration attach from a fresh store snapshot and likewise deliver the familiar full data shape to `init/1`. Transient types continue to receive their original data. Rejected: issue #47's literal `%{id: id}` for every durable attach, because it breaks T44's pre-commit attach contract; reusing full `attach_data.components` on restart, because it resurrects stale state. Do not change the public `Spawn.spawn/4` arguments or the existing parent routing.

**Persistence boundary:** The Server owns the live snapshot and serializes event delivery, timer flush, explicit flush, and immediate save in its mailbox. After a callback, copy only the current `Components` into that snapshot; never persist arbitrary callback state. A successful `Store.save/2` replaces the snapshot and clears exactly the saved dirty set. A failed save keeps dirty data and reports the error; no caller receives success before commit. Normal `terminate/2` attempts one final save before the entity callback; hard kills and failed DB writes can lose changes since the last completed flush. `Store.save/2` remains the sole transaction boundary for row/version changes. Keep T42's optimistic `:stale` error visible rather than silently overwriting another writer.

**Interfaces and configuration:** Add a synchronous `AlchemyCore.Entity.Server.flush/1` for deterministic tests and operational flushing; it runs the same code path as `:flush_tick`. Add `dispatch_and_save/2` for ownership-critical events: it handles the event and commits its durable changes before replying. If save fails, return the error and retain the dirty state for a retry. Avoid exposing a mutation function across processes. Configure `:flush_interval_ms` under `config :alchemy_core, AlchemyCore.Entity.Server` with default `5_000` ms; reject non-positive values at startup and schedule only one timer per live Server. Configure `:load_cap` under `config :alchemy_core, AlchemyCore.Entity.Loader` with default `8`; require a positive integer. The cap is per container, including rehydration, not global. A configured `:world_id` under `config :alchemy_core, AlchemyCore.Entity.BootLoader` selects boot loading; `nil` leaves the existing no-world development/test startup intact. Inject `repo:` and `registry:` in loader/test entry points; production defaults are `Alchemy.Repo` and `PluginRegistry.table_name/0`. Do not hard-code any service port.

**Telemetry contract:** Emit `[:alchemy, :entity, :unknown_type]` with `%{count: 1}` and `%{entity_id: id, owner_plugin: owner, type: type, parent_id: parent_id}` when a stored type cannot resolve; skip it and leave its row unchanged. Emit `[:alchemy, :entity, :world, :offline]` once for a configured root Branch give-up, with `%{count: 1}` and `%{entity_id: id, severity: :critical, reason: reason}`. Emit `[:alchemy, :entity, :quarantine, :set]` and `[:alchemy, :entity, :quarantine, :cleared]`, each with `%{count: 1}` and `%{entity_id: id, parent_id: parent_id}`; set also carries `reason`. Emit only on a real DB state transition, after commit. Preserve existing `:failed`, `:child, :gave_up`, and `:child_failed` contracts. Rejected: deriving alerts from logs or reusing failure telemetry for the world, because consumers could not distinguish the final offline state.

**Boot and rehydration:** Start BootLoader after PluginSupervisor has installed registrations and after EntitySupervisor and Repo are ready; update the exact-order supervision test. It reads the configured world row, skips quarantine, resolves type metadata, and attaches at the root. A container's ready Server triggers one loader pass for its own `Contents`, after ready publication; a new Contents incarnation triggers another pass after its replacement Server is ready. The loader queries immediate children by `parent_id`, excludes quarantined rows, resolves each type through the registry, and attaches each under that container's Contents. Never attach descendants directly under the shared root. Deduplicate overlapping passes by container/Contents incarnation; treat already-attached children as success. Limit in-flight child preparation to `load_cap`, while accepting that `Contents.start_child/2` serializes final Branch starts inside one container. This is a conservative bound and preserves T43 parent ownership. Count active fixture `init/1` starts in S10 and verify the configured ceiling; do not claim that this design guarantees saturation of the cap. Rejected: parallel workers calling `Branch.start_link/1` themselves, because their ownership link would bypass Contents.

**Quarantine and failure order:** When Contents observes a failed child Branch, persist quarantine before its existing best-effort `:child_failed` event. This keeps persistence independent of whether the container Server is ready or its plugin handles the event. Set `quarantined_at` idempotently for a persisted child; a transient child has no row and remains an in-memory failure only. Clear through an explicit admin `clear_quarantine(id)` API; neither clearing nor setting immediately attaches a process. Both operations use an atomic DB update and advance `lock_version` so stale snapshots cannot overwrite the state. A loader checks quarantine again just before attach to close the scan/clear race. A failed quarantine write is reported and retried with bounded backoff while the child remains absent; do not turn a DB outage into a container crash loop. BootLoader monitors the configured world Branch and emits the offline event only when that Branch gives up, not on each Server restart; on boot attach failure, report a startup error rather than a false running world.

**Test discipline:** Task 1 alone writes failing assertions for **all** automated S1–S14; S13 uses the existing `entity_spawn_test.exs` regression without a duplicate test unless the attach path changes. Keep fixtures additive. For S1/S2 kill the Server without `terminate/2` after controlling the last completed flush. For S3/S14 invoke the synchronous flush trigger, never wait on wall time. For S8/S12 drive restart limits by telemetry and monitored process transitions. For S10 use a gate/counter to prove the in-flight bound, and release gates until all children attach. For S14 inject a row-write failure inside Store's transaction and assert both component rows and version remain pre-flush. Use unique IDs, bounded message barriers, telemetry handler cleanup, and root detach cleanup. New DB-backed process tests are `async: false`; check out Sandbox once in the test process and put the repo in `{:shared, self()}` mode for the test's lifetime so Server, Contents, loader, and fixture processes can query it. Restore manual mode in `on_exit` only after all branches/tasks have stopped. Rejected: per-PID `Sandbox.allow/3` for dynamically restarted descendants, because new PIDs can race the grant.

Run targeted scenario files and the unchanged S13 regression, then `mix test`, `mix compile --warnings-as-errors`, and `mix format --check-formatted`. Before PR, dispatch QA on the cheapest cloud tier to run the full suite once. Do not weaken red assertions to pass implementation. Documentation must state plainly: **changes after the last successful flush are lost on a hard crash**.

## Waves

Six sequential waves: all red tests; Server durability; boot and container loading; quarantine and alert handling; documentation; integrated QA. No tasks share a wave, so no file ownership overlaps within a wave. Later waves may edit test fixtures only to fix a real harness flaw, never to relax coverage.

### Task 1. Write failing lifecycle and recovery scenarios
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/entity_restart_recovery_test.exs, apps/alchemy_core/test/entity_flush_test.exs, apps/alchemy_core/test/entity_boot_loader_test.exs, apps/alchemy_core/test/entity_rehydration_test.exs, apps/alchemy_core/test/entity_quarantine_test.exs, apps/alchemy_core/test/entity_load_cap_test.exs, apps/alchemy_core/test/entity_unknown_type_test.exs, apps/alchemy_core/test/entity_world_offline_test.exs, apps/alchemy_core/test/support/fixture_entities.ex, apps/alchemy_core/test/support/fixture_plugins.ex, apps/alchemy_core/test/support/entity_helpers.ex, apps/alchemy_core/test/supervision_order_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13, S14

Write the approved QA scenarios before runtime implementation. Invoke future APIs with `apply/3` where needed to keep red tests compiling. S13 is an unchanged regression run of “a durable child is persisted and attached under a durable container.” Assert the exact telemetry names/metadata and configuration keys above. Include the ordering probe for parent readiness, the transactional failure injection from T42, and the Sandbox shared-mode cleanup. Record baseline S13 and expected red results; do not change implementation in this task.

### Task 2. Implement durable Server snapshots and save paths
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy/entity/spawn.ex, apps/alchemy_core/lib/alchemy_core/entity/server.ex, apps/alchemy_core/lib/alchemy_core/entity/branch.ex, apps/alchemy_core/lib/alchemy_core/entity/store.ex, config/config.exs
**Covers:** S1, S2, S3, S4, S5, S13, S14

Carry the clean, saved snapshot through first Spawn attach; mark durable attach context without changing the public spawn API. Make Server reload from Store on later durable incarnations, resolve component modules from registrations, and deliver full restored data to the entity callback. Keep the first pre-commit attach on its supplied snapshot. Ensure Branch's stored Server spec signals the subsequent-incarnation path, including `:rest_for_one` Server-only restart. Implement one flush timer, synchronous flush, `dispatch_and_save/2`, and a normal-termination flush using one serialized save function. Preserve dirty state on save error and Store transaction atomicity. Keep transient entities DB-free. Run S1–S5, S13, S14 and the existing Store/Spawn suites.

### Task 3. Boot the world and rehydrate container children
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 2
**Files:** apps/alchemy_core/lib/alchemy_core/entity/loader.ex, apps/alchemy_core/lib/alchemy_core/entity/boot_loader.ex, apps/alchemy_core/lib/alchemy_core/entity/contents.ex, apps/alchemy_core/lib/alchemy_core/entity/server.ex, apps/alchemy_core/lib/alchemy_core/entity/store/query.ex, apps/alchemy_core/lib/alchemy_core/application.ex, config/config.exs, apps/alchemy_core/test/supervision_order_test.exs
**Covers:** S6, S7, S10, S11, S13

Add a parent-id child query and boot loader with injected repo/registry for tests. Resolve persisted `{owner_plugin, type}` to the registered `{owner, name}` key without creating atoms from DB strings. Attach the world after plugin registrations are ready. Trigger a container load only after that Server publishes ready; deduplicate by Contents incarnation, skip already-live children, and keep child attachment under Contents. Use a bounded per-container preparation queue with `load_cap` and retain synchronous Contents ownership. Unknown types emit the fixed event and remain stored. Run S6, S7, S10, S11, the S13 regression, and the exact-order test.

### Task 4. Quarantine failed children and alert on world give-up
**Role:** dev
**Tier:** pool
**Wave:** 4
**Depends on:** 3
**Files:** apps/alchemy_core/lib/alchemy_core/entity/quarantine.ex, apps/alchemy_core/lib/alchemy_core/entity/store.ex, apps/alchemy_core/lib/alchemy_core/entity/contents.ex, apps/alchemy_core/lib/alchemy_core/entity/loader.ex, apps/alchemy_core/lib/alchemy_core/entity/boot_loader.ex
**Covers:** S8, S9, S11, S12

Persist quarantine when Contents observes a failed child Branch, before emitting its `:child_failed` event, with idempotent update and observable failure/retry. Add the admin clear API and fixed set/clear telemetry. Ensure boot and every rehydration pass skip quarantined rows while retaining unknown-type rows untouched. Monitor only the configured world root Branch for give-up and emit the critical offline event once. Run S8, S9, S11, S12 plus the existing container failure tests.

### Task 5. Document the snapshot durability contract
**Role:** tech-writer
**Tier:** pool
**Wave:** 5
**Depends on:** 4
**Files:** README.md, apps/alchemy_core/lib/alchemy_core/entity/server.ex, apps/alchemy_core/lib/alchemy_core/entity/boot_loader.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13, S14

Document flush interval and load-cap defaults and overrides, configured world ID, immediate-save API, quarantine/clear behavior, and telemetry names. State the exact durability limit: changes after the last successful flush are lost on a hard crash. Describe normal termination as best effort and explain that clearing quarantine waits for the next load cycle. Keep this documentation-only task from changing code behavior.

### Task 6. Verify the integrated task
**Role:** qa
**Tier:** pool
**Wave:** 6
**Depends on:** 5
**Files:** none — verification only
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10, S11, S12, S13, S14

Run all new scenario files, the unchanged S13 regression, full `mix test`, compile with warnings as errors, and format check. Confirm no new migration, no transient component rows, and no partial rows/version on failed save. Review the readiness order, per-container cap, restart isolation, idempotent quarantine, and exact telemetry. Report failures to the implementation owner without relaxing test assertions.
