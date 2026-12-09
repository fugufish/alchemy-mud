# Plan: Fix flaky S8 supervisor restart observation
**Status:** Approved
**Task:** T116 Fix flaky S8 in AlchemyCore.PluginSupervisorCrashTest (#116)
**PRD:** GitHub issue #116@382fbb5 (task brief; no separate PRD)
**User-visible:** no — this changes test observation only

## Global constraints

Source of truth: approved `qa-plan.md` at `c533337` (AC1–AC4, S1–S7, risk areas). No separate PRD, architecture, or UX document exists. Use the existing worktree and assigned ports. No product code, migrations, setup assets, accounts, flags, stubs, or new services. Keep S8's `times: 4` argument and its four hard assertions on `down == {:down, :shutdown}`, `children == []`, `listener_alive`, and `tcp_connect` unchanged. Do not change the production restart settings.

**Verified facts.** S8 calls `TestPluginStartup.observe_web_supervisor_crash/1` inside a peer. The helper kills the named `AlchemyWeb.Supervisor`, monitors the killed pid for `:DOWN`, and polls for any differently registered pid using one shared five-second deadline. The next iteration reads the name afresh and fails on `nil`. `AlchemyWeb.Supervisor.start_link/1` uses `name: __MODULE__`; `init/1` starts PubSub and Endpoint. `AlchemyCore.PluginWorkerSupervisor` uses child id `{:alchemy_web, AlchemyWeb.Supervisor}` and `max_restarts: 3, max_seconds: 5`. S8's peer-call timeout is 15 seconds.

**Likely root cause; evidence needed.** The new web supervisor can register its name before `init/1` finishes starting PubSub and Endpoint. After `:kill`, old children shut down asynchronously. A restart can encounter an old child name (`already_started`) or bound endpoint port (`eaddrinuse`) and die during `init/1`. The helper may briefly see that registered pid, then read `nil`, causing the `MatchError` at `plugin_startup.ex:142`. Failed restart attempts also consume the parent's restart budget; the subtree can shut down before the helper sees another replacement, causing the timeout at `:179`. Task 1 checks this hypothesis using peer supervisor reports or per-replacement exit reasons; it is not yet a confirmed project fact.

**Decision: confirm completed child startup.** Accept a replacement only when `Supervisor.which_children(subtree)` lists a live pid under `{:alchemy_web, AlchemyWeb.Supervisor}` and that pid equals `Process.whereis(AlchemyWeb.Supervisor)`. The parent lists the child only after its `start_link` succeeds. Monitor the subtree throughout each wait. Subtree `:DOWN` ends the loop and supplies the result reason; it is never a replacement timeout. Kill the which-children-confirmed pid, monitor its `:DOWN`, and record its reason. Drop the separate resolve/re-resolve/demonitor/retry dance. If a confirmed child dies before the kill, record its exit and continue toward subtree shutdown; never kill or assert on `nil`.

**S5 decision: exhaustion is the asserted product behavior.** Loop through “kill the confirmed replacement, then wait for a new confirmed replacement or subtree `:DOWN`.” Four issued kills (`times: 4`) remain the normal path. Continue when needed until the subtree shuts down, with a hard cap of eight issued kills. Failed startups may exhaust the budget before four test-issued kills; that still satisfies S5 when `down == {:down, :shutdown}` and `children == []` hold. Return `issued_kills` as a diagnostic field only; do not assert on it. Preserve the original four result-map keys and all four S8 assertions. If the cap is reached with the subtree still alive, fail with a diagnostic.

Bound each kill/replacement cycle independently at 1,500 ms and the final subtree wait at 1,000 ms. `8 × 1,500 ms + 1,000 ms = 13,000 ms`, leaving two seconds within the 15-second peer call for inspection overhead. Stop promptly on subtree `:DOWN`. If measured overhead makes this insufficient, adjust cap and bounds while keeping the total below 15 seconds, then rerun S1–S3. No fixed sleep or deadline-only fix.

**Rejected:** Trusting `Process.whereis/1` alone, requiring exactly four effective kills within five seconds, only increasing the shared deadline, inserting `Process.sleep/1`, or changing product restart settings. These leave the race or load-sensitive failure open, or weaken S8.

## Waves

Two sequential waves. Task 1 is a no-file-change baseline and evidence run; Task 2 changes only the test helper. S3 and S7 are post-fix full-suite verification. Use Maestro leases for heavy commands. Before PR creation, have `reviewer` inspect the diff and QA run full `mix test` once on the cheapest cloud tier.

### Task 1. Reproduce S8 and gather restart evidence
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** none (baseline output in task note; any temporary peer instrumentation is reverted and not committed)
**Covers:** S1, S2, S3, S6, S7
**Coverage note:** The checker requires every automated scenario in Task 1's index; Task 1 itself only runs the S1/S2 baseline.
**Executes:** S1, S2 baseline only; Task 2 executes S3, S6, and S7 after the fix

Run S1 from the umbrella root, selecting the exact test name in `plugin_supervisor_crash_test.exs`:

```bash
bin/queue-test apps/alchemy_core/test/plugin_supervisor_crash_test.exs --only "test:test S8: repeated kills of AlchemyWeb.Supervisor itself exhaust the plugin worker budget" --repeat-until-failure 100
```

Run S2 after loading the worktree environment and constraining BEAM schedulers:

```bash
set -a; . ./.env.worktree; set +a
elixir --erl "+S 2:2" -S mix test apps/alchemy_core/test/plugin_supervisor_crash_test.exs --only "test:test S8: repeated kills of AlchemyWeb.Supervisor itself exhaust the plugin worker budget" --repeat-until-failure 100
```

Record counts, elapsed time, and either failure shape. Capture peer Logger/SASL supervisor `start_error` and `child_terminated` reports, or each observed replacement pid and its exit reason, to test for `already_started`/`eaddrinuse` and budget consumption. The peer currently configures Logger at warning level. If reports are absent, use temporary local peer instrumentation and revert it before Task 2. A green baseline does not disprove an intermittent race. Commit no harness or S8 change.

### Task 2. Wait for confirmed web children or subtree shutdown
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** Task 1
**Files:** apps/alchemy_core/test/support/plugin_startup.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7

Refactor `observe_web_supervisor_crash/1` and its private wait helper only. Require the child-id/registered-pid agreement above before each kill; monitor the pid, issue `Process.exit(pid, :kill)`, and record its `:DOWN` reason. Watch the existing subtree monitor in every wait. Stop on subtree `:DOWN`, including before the fourth issued kill when failed restarts exhaust the budget. Otherwise wait for a new confirmed child and continue, up to eight issued kills. Use the stated per-cycle and final bounds. On cap or timeout report issued kills, exit reasons, and last child/registration state. Preserve `down`, `children`, `listener_alive`, and `tcp_connect`; add only diagnostic `issued_kills`. Update the docstring to describe the new loop, bounds, and unchanged result-map keys.

Review the diff against `382fbb5` for S4/S5: a transient registration cannot qualify as a replacement; `nil` never reaches a kill; subtree `:DOWN` ends waiting; S8's `times: 4` and four hard assertions are untouched. Rerun Task 1's exact S1/S2 commands. Run S6 with `bin/queue-test apps/alchemy_core/test/plugin_supervisor_crash_test.exs`. Run S3 as 20 full-suite `mix test --max-cases 32` iterations under the worktree environment, then S7 as one clean `mix test`; record results. Exclude only unrelated failures tied to a verified open tracker issue, never an S8 failure.

## Risks

- The startup-conflict explanation remains a hypothesis until Task 1 captures supervisor reports or exit reasons. If evidence differs, refine the helper while preserving AC1–AC4.
- Child inspection and name lookup are snapshots. A child may die after confirmation; its monitored exit and the subtree monitor determine the next step without treating a stale pid as a successful kill.
- The eight-kill cap can fail under extreme load if no five-second window accumulates enough restart attempts. Report timing and exit-reason evidence while preserving S8's hard assertions.
- Real peer boots make repeated runs costly. Record duration, use leases, and confirm unrelated full-suite failures against live tickets.

## Unresolved

No controller decision required. Task 1 must confirm or reject the startup-conflict hypothesis; Task 2 must measure whether the 13-second helper budget leaves sufficient peer-call overhead under contention.
