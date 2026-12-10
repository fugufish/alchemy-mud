# Task 1 baseline: S8 supervisor restart

**Date:** 2026-12-09
**Scope:** S1 and S2 baseline only; S3, S6, and S7 belong to Task 2 after the fix.
**Test selected:** `test S8: repeated kills of AlchemyWeb.Supervisor itself exhaust the plugin worker budget` in `apps/alchemy_core/test/plugin_supervisor_crash_test.exs`.

## Setup and commands

The worktree's `.env.worktree` supplied `DB_PORT`, `MUD_PORT`, and `WEB_PORT`; no port was hard-coded. `bin/setup` started the worktree's PostgreSQL service and created its test database. Mix's default home was read-only in this runner, so `MIX_HOME=/tmp/t116-mix` and `HEX_HOME=/tmp/t116-hex` were set for both runs. The first attempt at S1 stopped before any test with `File.Error: could not make directory ... /home/fugufish/.mix/archives/hex-2.8.0`; it is excluded from the counts below. The temporary Mix home was seeded with the installed Hex archive. S1's elapsed time includes dependency compilation.

S1, from the umbrella root (environment variables prefixed to the command; output redirected to `/tmp/t116-s1.log`):

```bash
MIX_HOME=/tmp/t116-mix HEX_HOME=/tmp/t116-hex bin/queue-test apps/alchemy_core/test/plugin_supervisor_crash_test.exs --only "test:test S8: repeated kills of AlchemyWeb.Supervisor itself exhaust the plugin worker budget" --repeat-until-failure 100
```

S2, from the umbrella root (output redirected to `/tmp/t116-s2.log`):

```bash
set -a; . ./.env.worktree; set +a
MIX_HOME=/tmp/t116-mix HEX_HOME=/tmp/t116-hex elixir --erl "+S 2:2" -S mix test apps/alchemy_core/test/plugin_supervisor_crash_test.exs --only "test:test S8: repeated kills of AlchemyWeb.Supervisor itself exhaust the plugin worker budget" --repeat-until-failure 100
```

| Run | Completed iterations | Wall time | Exit | Failure |
| --- | ---: | ---: | ---: | --- |
| S1 | 51 of 100: 50 passed, 51st failed | 38 s | 2 | `RuntimeError: timed out waiting for a replacement AlchemyWeb.Supervisor after a kill` at `plugin_startup.ex:179` |
| S2 | 6 of 100: 5 passed, 6th failed | 7 s | 2 | Same replacement timeout at `plugin_startup.ex:179` |

Each failing invocation itself took 5.3 seconds. Both commands used `--repeat-until-failure`, so they stopped at the first failing iteration. The uninstrumented peer logs showed `AlchemyWeb.Endpoint` and `AlchemyWeb.PubSub.Supervisor` terminating after `:killed`, but no supervisor `start_error` or `child_terminated` report with a restart reason.

## Restart evidence

For diagnosis only, I temporarily traced process spawn/register/unregister/exit events from the plugin worker subtree and printed the observer's pending trace and subtree `:DOWN` messages on failure. The trace was run with the same S2 command and assigned ports. It was reverted afterward; `plugin_startup.ex` has no diff.

The first trace run stopped on iteration 59 (58 passed; 21 s wall time) with the other reported failure shape: `MatchError false` at the `true = is_pid(pid)` assertion. Its trace showed replacement `#PID<0.874.0>` registering `AlchemyWeb.Supervisor`, unregistering, and exiting during startup:

```text
{:trace, #PID<0.874.0>, :register, AlchemyWeb.Supervisor}
{:trace, #PID<0.874.0>, :unregister, AlchemyWeb.Supervisor}
{:trace, #PID<0.874.0>, :exit,
 {:shutdown, {:failed_to_start_child, Phoenix.PubSub,
              {:already_started, #PID<0.251.0>}}}}
** (MatchError) no match of right hand side value: false
```

The second, more focused trace run stopped on iteration 33 (32 passed; 20 s wall time) with the replacement timeout. It recorded the transient replacement pid in `await_replacement/3`, then three failed startup attempts and subtree shutdown while that helper continued waiting for a new registration:

```text
{:t116, :timeout, [#PID<0.874.0>],
 [
   {:trace, #PID<0.874.0>, :register, AlchemyWeb.Supervisor},
   {:trace, #PID<0.874.0>, :unregister, AlchemyWeb.Supervisor},
   {:trace, #PID<0.874.0>, :exit,
    {:shutdown, {:failed_to_start_child, Phoenix.PubSub,
                 {:already_started, #PID<0.251.0>}}}},
   {:trace, #PID<0.875.0>, :register, AlchemyWeb.Supervisor},
   {:trace, #PID<0.875.0>, :unregister, AlchemyWeb.Supervisor},
   {:trace, #PID<0.875.0>, :exit,
    {:shutdown, {:failed_to_start_child, Phoenix.PubSub,
                 {:already_started, #PID<0.251.0>}}}},
   {:trace, #PID<0.876.0>, :register, AlchemyWeb.Supervisor},
   {:trace, #PID<0.876.0>, :unregister, AlchemyWeb.Supervisor},
   {:trace, #PID<0.876.0>, :exit,
    {:shutdown, {:failed_to_start_child, Phoenix.PubSub,
                 {:already_started, #PID<0.251.0>}}}},
   {:trace, #PID<0.197.0>, :exit, :shutdown},
   {:DOWN, _, :process, #PID<0.197.0>, :shutdown}
 ]}
** (RuntimeError) timed out waiting for a replacement AlchemyWeb.Supervisor after a kill
```

**Conclusion:** The startup-conflict hypothesis is confirmed for `Phoenix.PubSub`'s `already_started` reason. A replacement can register before its child startup completes, then unregister and die. Repeated failed starts consumed the subtree's restart budget, as shown by its `:shutdown` after three failed attempts; the observer still timed out waiting for a replacement. No `eaddrinuse` event was observed, so that alternative remains unconfirmed. S1 and S2 fail on the current helper; post-fix reliability remains for Task 2 to prove.
