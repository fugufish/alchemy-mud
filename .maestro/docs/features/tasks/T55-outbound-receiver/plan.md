# Plan: Outbound receiver
**Status:** Approved
**Task:** T55 Outbound receiver (#55)
**PRD:** GitHub issue #55@e83c82d

## Global constraints

Sources: issue #55 AC1–AC6 as the approved `qa-plan.md` @ `63cf6b5` (S1–S10) maps them, plus plan review `20261207T200104-reviewer-e4009a`. The GitHub API was rate-limited from this worktree, so the plan takes the AC text from the QA plan's Source column and the controller's brief, not from the issue.

Scope: outbound `:presentation` delivery stops calling `AlchemyCore.Connection.push/2` directly. It dispatches through a core behaviour, `Alchemy.Outbound`, using the implementing module recorded **per binding** in `SessionRoutes`. Telnet `Connection` pids and future non-Connection receivers (for example #25 Phoenix channel pids) can then be bound on the same node at the same time, and each one receives frames through its own module. This is one PR and touches `alchemy_core` only. It adds no Phoenix, no `alchemy_web`/`alchemy_runtime` dependency, and no `mix.exs` or `config/*.exs` change.

**Verified on this worktree (base e83c82d):**
- `Delivery.deliver/2` (`lib/alchemy_core/notifier/delivery.ex`) handles outbound `:presentation` rows today as follows: build `{:text, text}` from `payload["text"]`, call `SessionRoutes.lookup/2`, and on `{:ok, pid}` call `AlchemyCore.Connection.push(pid, frame)`. It maps `:ok → :ok`, `{:error, :closed} → {:error, :closed_session}`, and passes any other `{:error, r}` through. A lookup result of `:error` becomes `{:error, :closed_session}`. `Delivery` is the only caller of `SessionRoutes.bind`/`lookup` in `lib/`.
- `Connection.push/2` is `GenServer.call(conn, {:push, message})`. It catches every `:exit` and returns `{:error, :closed}`.
- `SessionRoutes` state is `%{bindings: %{key => pid}, identities: %{pid => {:current | :superseded, key}}, monitors: %{pid => ref}}`. `bind/3` accepts any pid, and `lookup/2` returns `{:ok, pid} | :error`.
- `Worker` builds the `%Delivery{}` and runs `{Delivery, nil}` (the default receiver) in a spawned process (`worker.ex` line 81, `:erlang.spawn_opt`). It acks on `:ok`. For an outbound row it postpones `{:error, :closed_session}` without charging (`postponements + 1`, `attempts` unchanged), and it charges every other error. Charging is decided by the return value alone. This task does not touch `Worker`.
- The regression files `notifier_outbound_frame_test.exs`, `notifier_session_routes_test.exs` and `notifier_expiry_test.exs` bind fake GenServers with `bind/3` and rely on the `{:push, frame}` call protocol and on exit → `:closed` (`DyingConnection`).
- `AlchemyCore.NotifierCase` provides `start_notifier/1` (an isolated instance on `AlchemyCore.TestNotifierRepo`) and row cleanup. `notifier_dead_letter_test.exs` and `notifier_expiry_test.exs` read `state, attempts, postponements` from `notifier_messages` after delivery.
- `AlchemyCore.TestTransport.connect/1`, `conn_pid/1` and `recv/2` start a real `Connection` over an in-memory transport and read what it wrote.
- Core behaviours live in `lib/alchemy/` under `Alchemy.*` (`Alchemy.Session`, `Alchemy.EventHandler`). No existing module covers outbound push, so the name `Alchemy.Outbound` stands.

### Decision: per-binding dispatch through `SessionRoutes.bind/4`

- **`Alchemy.Outbound`** (new, `lib/alchemy/outbound.ex`) defines `@callback push(pid(), {:text, String.t()}) :: :ok | {:error, :closed} | {:error, term()}`. Implementations deliver the frame to that pid. They return `{:error, :closed}` when the pid is gone and should not exit. It has no `impl/0` and no app-env lookup.
- **`AlchemyCore.Connection`** declares `@behaviour Alchemy.Outbound` and marks its existing `push/2` with `@impl Alchemy.Outbound`. The body and spec stay the same.
- **`SessionRoutes.bind/4`** `(session_id, incarnation, pid, module)` is new. It records `module` for the pid in a new `modules: %{pid => module}` map that sits beside `identities` and `monitors` and is cleared on the pid's `:DOWN`. `bind/3` stays and delegates to `bind/4` with `AlchemyCore.Connection`, so its documented behaviour and return values do not change. Like its incarnation, a pid's module is fixed for its whole life. The holder may repeat a bind with the same module. Rebinding with a different module returns `{:error, :module_mismatch}` and changes nothing. All the existing superseded, already_bound and idempotency rules apply unchanged before the module check. `bind/4` guards `is_atom(module)`. It does not call `Code.ensure_loaded?`, which keeps the GenServer free of side effects.
- **`SessionRoutes.lookup_receiver/2`** is new and returns `{:ok, {pid, module}} | :error`. `lookup/2` keeps its documented `{:ok, pid} | :error` shape.
- **`Delivery`'s** outbound clause calls `lookup_receiver/2` and then `module.push(pid, frame)` with the mapping below. The string `Connection.push` no longer appears in `delivery.ex` (S10), and `Delivery` no longer names `AlchemyCore.Connection`.

**Result mapping in Delivery (invariant).**

| Outcome of lookup / `module.push(pid, frame)` | Delivery returns | Worker |
|---|---|---|
| `:ok` | `:ok` | ack |
| lookup `:error` (no binding, or the binding was cleared on `:DOWN`) | `{:error, :closed_session}` | postpone, uncharged |
| `{:error, :closed}` or `{:error, :closed_session}` | `{:error, :closed_session}` | postpone, uncharged |
| the callback exits (`catch :exit, reason`) and the exit's **call context names the bound pid**: `{r, {GenServer, :call, [^pid \| _]}}` or the Erlang form `{r, {:gen_server, :call, [^pid \| _]}}` (likewise `{r, {:gen, :call, [^pid \| _]}}`), where `r` is one of `:noproc`, `:normal`, `:shutdown`, `{:shutdown, _}`, `:killed`, `:noconnection` | `{:error, :closed_session}` | postpone, uncharged |
| any other exit, which notably includes: **bare** gone-process reasons with no call context naming the bound pid (`exit(:shutdown)`, `exit(:noproc)`); `:timeout` / `{:timeout, {GenServer, :call, _}}`; custom reasons such as `{:boom, _}`; a wrapped reason whose call targeted another pid or a registered name. This holds even if the bound pid dies before Delivery returns | `{:error, {:receiver_exit, reason}}` | charged |
| any other `{:error, reason}` | `{:error, reason}` unchanged | charged |
| the callback raises, or returns a non-conforming value | not caught; the existing Worker path | charged |

Reason: `bind/4` lets third-party modules in, and they may let exits escape where `Connection.push/2` catches them. Exits are classified **by the exit reason alone**, through a private `closed_exit?(reason, pid)` in `Delivery`. Delivery never calls `Process.alive?/1` afterwards: that check races with a pid that times out and then dies, and it would wrongly postpone a real timeout. Only an exit whose call context names the bound pid and whose reason says that pid was gone or exited counts as a closed session. A bare `:shutdown` or `:noproc` cannot be told apart from the callback's own process or link shutting down, or from a call to some unrelated process. Such exits are charged as `{:receiver_exit, reason}`. Anything else, including a timeout, is charged too. An implementation that finds the receiver dead by its own means (for example a monitor, or a failed `send` to a channel registry) must return `{:error, :closed}` and must not exit. `raise` stays uncaught, as it is today.

**Default `Connection` receiver keeps today's results (known behaviour, not changed in this PR).** The issue says Telnet keeps today's results and `Connection.push/2` stays the Telnet API, so `Connection.push/2` is unchanged. It still catches *every* call exit, including `:timeout` and custom crash reasons, and returns `{:error, :closed}`, which Delivery maps to the uncharged `{:error, :closed_session}`. Exit classification therefore applies only to receivers that let exits escape. For a `bind/3` (default `Connection`) binding, a push timeout or crash stays uncharged and postponed, exactly as on base e83c82d. Document this in the `Delivery` and `Alchemy.Outbound` moduledocs. Record it as a candidate follow-up: narrow `Connection.push/2` so it returns `{:error, :closed}` only for gone-process reasons. That follow-up would change Telnet results, so it needs its own issue. The controller or triager files it; this PR does not.

**Process-message contract considered.** One shared message (for example `send(pid, {:alchemy_outbound, frame})`) would not need a module. It is not strictly better. It cannot give back a synchronous `:ok`/`{:error, :slow_client}`, which the existing ack and charging semantics depend on. A shared call message would also re-encode `Connection`'s private `{:push, _}` protocol as the public API, which is exactly what this task removes. Per-binding modules keep the `push/2` result contract and never route a non-Connection pid through `Connection.push/2`.

Rejected:
- *An app-wide implementation from `Application.get_env` (the previous draft).* Only one module can serve the whole node, so Telnet `Connection` pids and #25 channel pids could not be bound at the same time.
- *Changing `lookup/2` to return `{pid, module}`, or changing the shape of `bindings`.* That breaks the documented `lookup/2` contract and the existing callers and tests (S9). The new `lookup_receiver/2` plus a separate `modules` map avoids it.
- *The receiver arg* (`receiver: {Delivery, module}`). This is still one module per notifier instance, so it has the same single-population flaw.
- *A shared process-message contract.* See above.

**Other invariants.** Inbound `:command` rows never consult `SessionRoutes` or any `Alchemy.Outbound` module (S6). Unsupported payloads still return `{:error, :unsupported_presentation}` before any lookup. `Alchemy.Outbound` and `connection.ex` contain no `Phoenix`, `AlchemyWeb` or `AlchemyRuntime` substring (S8). Moduledoc updates: `Delivery` describes per-binding dispatch and the mapping table. `SessionRoutes` documents `bind/4`, `lookup_receiver/2`, the fixed module per pid, `:module_mismatch`, and the `bind/3` default. Its existing paragraphs stay, with "lookup followed by `Connection.push/2`" changed to "lookup followed by the bound module's `push/2`".

**Test discipline.** `apps/alchemy_core/test/notifier_outbound_receiver_test.exs` uses `AlchemyCore.NotifierCase, async: false`, because it starts isolated notifier instances and installs global call tracing. These files are not edited, and any edit to them counts as a regression (S7, S9): `notifier_outbound_frame_test.exs`, `notifier_session_routes_test.exs`, `notifier_expiry_test.exs`, `notifier_dead_letter_test.exs` and `dependency_graph_test.exs`. Use unique session ids, and unbind or stop processes in `on_exit`.

**Seed data / accounts.** None are needed. No scenario is user-facing, so there are no test accounts, flags or stub services. Everything runs in `mix test` against the worktree's test database. Read `DB_PORT` from `.env.worktree` and never hard-code a port.

**Verification.** From the worktree root, run `mix test` on these files: `apps/alchemy_core/test/notifier_outbound_receiver_test.exs`, `notifier_outbound_frame_test.exs`, `notifier_session_routes_test.exs`, `notifier_expiry_test.exs`, `notifier_dead_letter_test.exs` and `dependency_graph_test.exs`. Then run `mix test`, `mix compile --warnings-as-errors` and `mix format --check-formatted`. Take a Maestro lease before running the full suite. The pre-PR full run belongs to the controller's later `qa` dispatch. This plan changes no code or tests.

## Waves

- Wave 1: Task 1 alone. It writes failing tests for every automated scenario S1–S10, plus the mixed-population and death-during-push cases. S7 and S9 are existing files that run unmodified.
- Wave 2: Task 2. It adds `Alchemy.Outbound`, `bind/4` with `lookup_receiver/2`, and per-binding dispatch in `Delivery`.

### Task 1. Write failing tests for outbound receiver scenarios S1–S10
**Role:** qa
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/notifier_outbound_receiver_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10

Create `AlchemyCore.NotifierOutboundReceiverTest` (`use AlchemyCore.NotifierCase, async: false`). Queue-level cases enqueue an outbound `:presentation` row with `AlchemyCore.Notifier.enqueue(%{direction: :outbound, session_id:, session_incarnation:, message_type: :presentation, payload: %{text: ...}, schema_version: 1}, repo: AlchemyCore.TestNotifierRepo)`. They then `start_notifier/1` with the default receiver (no `:receiver` option, so `{Delivery, nil}` runs), and poll `SELECT state, attempts, postponements FROM notifier_messages WHERE id = $1` until the expected row appears, the way `notifier_expiry_test.exs` does. Use a short `poll_interval_ms` and `retry_base_ms`. Keep the TTL long enough that the row does not expire during the assertion.

Doubles defined in the test file:
- `PidOutbound` (`@behaviour Alchemy.Outbound`): `push(pid, frame)` does `send(pid, frame)` and returns `:ok`.
- `SlowOutbound`: returns `{:error, :slow_client}` without contacting the pid.
- `DyingOutbound`: `push(pid, _frame)` makes the pid exit with `:normal` (or `:shutdown`) while a `GenServer.call(pid, :ping)` is in flight, so the exit escapes the callback as `{:normal, {GenServer, :call, [pid | _]}}`.
- `NoprocOutbound`: `push(pid, _frame)` does `GenServer.call(pid, :ping)` on a pid that is already dead, so the callback exits with `{:noproc, {GenServer, :call, [pid | _]}}`.
- `BareExitOutbound`: `push(_pid, _frame)` calls `exit(:shutdown)` (one variant) or `exit(:noproc)` (another), with no call context, and leaves the bound pid alive.
- `CrashOutbound`: like `DyingOutbound`, but the pid exits with a custom reason `:boom`, so the callback exits with `{:boom, {GenServer, :call, _}}`.
- `TimeoutThenDieOutbound`: `push(pid, _frame)` tells the pid to exit, then does `exit(:timeout)`. The bound pid is dead before Delivery returns, but the reason is `:timeout`.
- A `receiver/1` helper spawns a plain process that forwards every message to the test as `{:received, self(), msg}`. A stray `Connection.push/2` call would therefore show up as `{:received, _, {:"$gen_call", _, {:push, _}}}`.

Global trace helper: `:erlang.trace_pattern({AlchemyCore.Connection, :push, 2}, true, [:global])` and `:erlang.trace(:all, true, [:call, {:tracer, self()}])`, both reverted in `on_exit`. Delivery runs in a Worker-spawned process, so tracing must cover every process.

- **S1 (AC1).** Use a real `Connection` via `TestTransport.connect/1` and `conn_pid/1`, bound with `bind/3`. Enqueue `"hello"` and start the notifier. Assert a `Connection.push` trace with `{:text, "hello"}`, then `TestTransport.recv/2` returns bytes containing `hello`, then the row reaches the acked state. Also assert `SessionRoutes.lookup_receiver/2` returns `{:ok, {conn, AlchemyCore.Connection}}` and that `lookup/2` still returns `{:ok, conn}`.
- **S2 (AC2).** Bind a `receiver/1` pid with `SessionRoutes.bind(session_id, inc, pid, PidOutbound)`. Enqueue and run the notifier. Assert `{:received, ^pid, {:text, "hello"}}` arrives, the row acks, no `Connection.push` trace occurs, and no `{:"$gen_call", _, _}` reaches the pid.
- **Mixed population (AC2, review item 2).** In one notifier run, bind a real `Connection` session A with `bind/3` and a `PidOutbound` session B with `bind/4`. Enqueue one row for each. Assert A's transport receives A's text and B's pid receives `{:text, b_text}`. Assert exactly one `Connection.push` trace, whose first argument is A's conn pid. Assert neither receiver gets the other's text, and both rows ack.
- **`bind/4` contract.** Repeat `bind/4` with the same module and get `:ok`. Rebind the same pid and pair with a different module and get `{:error, :module_mismatch}`; the binding is unchanged. `bind/3` on a pid first bound with `bind/4` and a non-default module also returns `{:error, :module_mismatch}`. After the pid exits, `lookup_receiver/2` returns `:error`.
- **S3 (AC3).** Death during push, classified by call context and reason. The third-party doubles reach the bound pid through `GenServer.call/3`, so the pid's death produces the wrapped form that names the bound pid. (a) A `DyingOutbound` binding: the callback exits with `{:normal, {GenServer, :call, [^pid | _]}}` and `Delivery.deliver/2` returns `{:error, :closed_session}`. (b) A `NoprocOutbound` binding: `{:noproc, {GenServer, :call, [^pid | _]}}` → `{:error, :closed_session}`. (c) The default module (`bind/3`) bound to a GenServer that kills itself inside `handle_call({:push, _})`, like `DyingConnection`: `{:error, :closed_session}`. Repeat (a) and (c) through the queue and assert the row is `pending` with `attempts == 0` and `postponements >= 1`. Also cover kill-before-delivery: bind, kill, await `:DOWN`, deliver, and get `{:error, :closed_session}`.
- **Exit classification is by reason, not liveness (controller decision).** A `TimeoutThenDieOutbound` binding: `Delivery.deliver/2` returns `{:error, {:receiver_exit, :timeout}}` even though the bound pid is dead before it returns. Through the queue, `attempts` increments (charged) and `postponements` does not. A `CrashOutbound` binding returns `{:error, {:receiver_exit, {:boom, _}}}`, which is charged. **Bare gone-process reasons are charged (third review).** With the bound pid still alive, `BareExitOutbound` returns `{:error, {:receiver_exit, :shutdown}}` in the `exit(:shutdown)` variant and `{:error, {:receiver_exit, :noproc}}` in the `exit(:noproc)` variant. Through the queue, the `:shutdown` variant increments `attempts`, leaves `postponements` unchanged, and the row is not postponed. A double that `raise`s is not caught by Delivery, and the row is charged through the existing Worker path.
- **Default receiver keeps today's mapping (pin).** Bind with `bind/3` a GenServer that `exit(:boom)`s inside `handle_call({:push, _})`. `Delivery.deliver/2` returns `{:error, :closed_session}`, unlike the `CrashOutbound` case, because `Connection.push/2` catches the exit and returns `{:error, :closed}`. Through the queue the row is postponed and not charged. This pins the documented known behaviour. The existing `DyingConnection` case in `notifier_session_routes_test.exs` (S9) already pins the `:kill` path, but nothing pins a non-gone crash reason, so this case is new.
- **S4 (AC3).** No binding: `Delivery.deliver/2` returns `{:error, :closed_session}`. Through the queue, the row stays `pending`, `attempts == 0`, `postponements >= 1`.
- **S5 (AC3).** Bind a live pid with `SlowOutbound`. `Delivery.deliver/2` returns exactly `{:error, :slow_client}`. Through the queue, `attempts` increments (charged) and `postponements` does not. A callback that does `exit(:timeout)` while the pid stays alive returns `{:error, {:receiver_exit, :timeout}}`, which is charged.
- **S6 (AC4).** With a `PidOutbound` binding present for some session, deliver an inbound `:command` row through `Delivery.deliver/2` while subscribed to the EventBus `:command` topic, as the inbound case in `notifier_session_routes_test.exs` does. Assert the event was dispatched with `payload["queue_message_id"]`, no `{:received, _, _}` arrived, and no `Connection.push` trace occurred.
- **S8 (AC6).** `File.read!` `lib/alchemy/outbound.ex` and `lib/alchemy_core/connection.ex` (resolved from `__DIR__`) and refute `"Phoenix"`, `"AlchemyWeb"` and `"AlchemyRuntime"`. Assert `{:push, 2} in Alchemy.Outbound.behaviour_info(:callbacks)` and that `Alchemy.Outbound` is in `AlchemyCore.Connection.module_info(:attributes)[:behaviour]`.
- **S10.** `File.read!` `lib/alchemy_core/notifier/delivery.ex` and refute that it contains `"Connection.push"` or `"AlchemyCore.Connection"`.
- **S7, S9.** Do not edit the regression files listed in Global constraints. Name them in this file's header comment as the coverage for S7 and S9.

Expected red on the base: compilation fails, or every case fails, because `Alchemy.Outbound`, `bind/4` and `lookup_receiver/2` do not exist. Confirm that the failures come from those missing names and not from unrelated code. Commit the test file only.

### Task 2. Add Alchemy.Outbound and per-binding dispatch
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** Task 1
**Files:** apps/alchemy_core/lib/alchemy/outbound.ex, apps/alchemy_core/lib/alchemy_core/connection.ex, apps/alchemy_core/lib/alchemy_core/notifier/session_routes.ex, apps/alchemy_core/lib/alchemy_core/notifier/delivery.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10

1. Create `Alchemy.Outbound` with the `push/2` callback. Its moduledoc states the contract: deliver to that pid. An implementation that detects a dead receiver itself must return `{:error, :closed}`, not exit. It also explains how a module is chosen per binding through `SessionRoutes.bind/4`, and how Delivery classifies escaped exits. A gone-process reason in a `GenServer`/`:gen_server`/`:gen` call context that names the bound pid becomes a closed session. Everything else becomes a charged `{:receiver_exit, reason}`: bare `:shutdown`/`:noproc`, `:timeout`, and other reasons. It states that the default `AlchemyCore.Connection` maps every call exit to `{:error, :closed}`, which is the known behaviour described in Global constraints.
2. `AlchemyCore.Connection`: add `@behaviour Alchemy.Outbound` and `@impl Alchemy.Outbound` on `push/2`. Leave the body unchanged.
3. `SessionRoutes`:
   - add `modules: %{}` to the init state;
   - add `bind/4` as a guarded `GenServer.call` of `{:bind, key, pid, module}`;
   - make `bind/3` delegate to it with `AlchemyCore.Connection`;
   - in the bind handler, keep the existing identity checks in order, then apply the module check: an unknown pid tracks the module, the same module is idempotent, and a different module returns `{:error, :module_mismatch}` without changing state;
   - add `lookup_receiver/2`;
   - drop the pid's module in `forget_pid/2`;
   - leave `lookup/2`, `unbind/2,3` and every existing return value unchanged;
   - update the moduledoc as stated in Global constraints.
4. In `Delivery`'s outbound clause, implement the mapping table from Global constraints using `lookup_receiver/2` and `module.push(pid, frame)`, with `try … catch :exit, reason` around the callback only. Classify with a private `closed_exit?(reason, pid)` that returns true only for `{r, {mod, :call, [^pid | _]}}`, where `mod` is in `[GenServer, :gen_server, :gen]` and `r` is one of the listed gone-process reasons. A bare reason never matches. Do not call `Process.alive?/1`, and do not rescue `raise`. Update the moduledoc, including the default-receiver known behaviour. The literal strings `Connection.push` and `AlchemyCore.Connection` must not appear anywhere in the file, comments included.
5. Do not edit `Worker`, `mix.exs`, `config/*.exs` or any test. Run the verification commands from Global constraints. Fix production code, not tests, until S1–S10 and the extra cases all pass.

The QA plan's risk list applies: S8 and S10 hardcode file paths. If review asks for a move or a rename, update Task 1's file in the same change.
