# Plan: Outbound receiver
**Status:** Draft
**Task:** T55 Outbound receiver (#55)
**PRD:** GitHub issue #55@e83c82d

## Global constraints

Sources: issue #55 acceptance criteria AC1–AC6 as mapped in the approved `qa-plan.md` @ `63cf6b5` (S1–S10). GitHub's API was rate-limited from this worktree when the plan was written, so the AC text was taken from the QA plan's Source column and the controller's brief, not re-read from the issue.

Scope: `AlchemyCore.Notifier.Delivery` must stop calling `AlchemyCore.Connection.push/2` directly for outbound `:presentation` rows. Instead it dispatches through a core behaviour, `Alchemy.Outbound`. That way a pid bound in `SessionRoutes` that is not a `Connection` can receive the frame through a configured implementation. One PR, `alchemy_core` only. No Phoenix, no `alchemy_web`/`alchemy_runtime` dependency, and no change to `mix.exs` deps.

**Verified on this worktree (base e83c82d):**
- `Delivery.deliver/2` (`apps/alchemy_core/lib/alchemy_core/notifier/delivery.ex`) handles outbound `:presentation` like this: it builds `{:text, text}` from `payload["text"]` and calls `SessionRoutes.lookup/2`. On `{:ok, pid}` it calls `AlchemyCore.Connection.push(pid, frame)` and maps the result: `:ok → :ok`, `{:error, :closed} → {:error, :closed_session}`, other `{:error, r}` passes through. A lookup that returns `:error` gives `{:error, :closed_session}`.
- `AlchemyCore.Connection.push/2` is `GenServer.call(conn, {:push, message})`. It catches `:exit` and returns `{:error, :closed}`. Its spec is `:ok | {:error, :slow_client | :closed}`.
- `SessionRoutes.bind/3` already accepts any pid. It monitors the pid and knows nothing about `Connection`. This task leaves its API, state and moduledoc semantics unchanged. Only one moduledoc sentence changes: it names `Connection.push/2` as the push step, and that becomes "the outbound push".
- `notifier_outbound_frame_test.exs` and `notifier_session_routes_test.exs` bind fake GenServers (`Connection`, `ClosedConnection`, `DyingConnection`) that implement only `handle_call({:push, frame}, …)`. They rely on the message protocol `GenServer.call(pid, {:push, frame})` and on exits being mapped to `:closed`. Both files are `async: false`.
- `Worker` decides charging from the return value alone: an outbound `{:error, :closed_session}` is postponed and not charged, and any other error is charged. This task does not touch `Worker`.
- Core behaviours already use the public `Alchemy.*` namespace in `apps/alchemy_core/lib/alchemy/` (`Alchemy.Session`, `Alchemy.EventHandler`, `Alchemy.Protocol.Handler`). No existing core module covers outbound push, so the default name `Alchemy.Outbound` stands.
- `AlchemyCore.TestTransport.connect/1` + `conn_pid/1` (`test/support/test_transport.ex`) start a real `AlchemyCore.Connection` over a test transport, which is what S1 needs.

**Decision: how Delivery reaches the implementation for a bound pid.** Use a behaviour module resolved from application config, with `AlchemyCore.Connection` as the default implementation:

- `Alchemy.Outbound` (new, `apps/alchemy_core/lib/alchemy/outbound.ex`) defines `@callback push(pid(), {:text, String.t()}) :: :ok | {:error, :closed} | {:error, term()}` and `impl/0`, which returns `Application.get_env(:alchemy_core, Alchemy.Outbound, AlchemyCore.Connection)`. The value is read on every call, not at compile time, so tests can `Application.put_env/3` a double and restore it in `on_exit`. The callback contract says an implementation must return `{:error, :closed}` (never exit) when the target process is gone.
- `AlchemyCore.Connection` declares `@behaviour Alchemy.Outbound` and marks `push/2` `@impl Alchemy.Outbound`. Its body and spec stay the same.
- `Delivery`'s outbound clause calls `Alchemy.Outbound.impl().push(pid, frame)` and keeps the existing result mapping. The string `Connection.push` no longer appears in `delivery.ex` (S10), and `Delivery` no longer names `AlchemyCore.Connection` at all.
- No config entry is added to `config/*.exs`. The default lives in `Alchemy.Outbound.impl/0`.

Why: it is the smallest change. `SessionRoutes.bind/3` and its stored state stay untouched. The default path still sends `GenServer.call(pid, {:push, frame})`, so the existing fake connections and the exit → `:closed` mapping keep working with unmodified tests (S9). S2 gets a configurable seam. The only new dependency is from `Delivery` and `Connection` onto a module inside `alchemy_core`.

Rejected:
- *Carry the implementing module in the binding* (`bind/4`, or storing `{pid, module}`). This changes `SessionRoutes`' state shape and lookup return (`{:ok, pid}`). It also forces every caller and both regression files to change, which breaks S9 and goes against "bind/3 stays as documented".
- *Message protocol only* (`Delivery` does `GenServer.call(pid, {:push, frame})` itself). There would be no behaviour to configure, so S2's "configure the double" has nothing to configure. `Delivery` would also take over `Connection`'s exit handling.
- *Pass the module through the receiver arg* (`receiver: {Delivery, outbound_module}`). Every existing `deliver(_, nil)` clause and the root notifier child spec would change, and the regression tests call `Delivery.deliver(delivery, nil)` directly.
- *Compile-time `Application.compile_env`*. Tests could not swap the double at runtime.

**Invariants.**
- Dead pid: `{:error, :closed}` → `{:error, :closed_session}`. Missing binding (`:error` lookup) → `{:error, :closed_session}`. Both are non-chargeable because `Worker` postpones them.
- Any other `{:error, reason}` from the implementation passes through unchanged and is charged. `{:error, :closed_session}` returned by an implementation passes through as itself.
- Inbound `:command` rows never touch `Alchemy.Outbound` (S6).
- Unsupported payloads still return `{:error, :unsupported_presentation}` before any lookup.
- Update the `Delivery` moduledoc to say outbound push goes through `Alchemy.Outbound` (default `AlchemyCore.Connection`). Keep the incarnation, replacement and charging paragraphs. Neither `Alchemy.Outbound` nor `Connection` may contain the substring `Phoenix` (S8).

**Test discipline.** The new test file `apps/alchemy_core/test/notifier_outbound_receiver_test.exs` is `async: false` because it mutates the `:alchemy_core` app env and installs call tracing. Restore the env in `on_exit`: `Application.delete_env/2` when it was unset before. `notifier_outbound_frame_test.exs`, `notifier_session_routes_test.exs` and `dependency_graph_test.exs` are not edited. Any edit to them counts as a regression (S7, S9). Bind with unique session ids and unbind in `on_exit`, following the pattern of the existing files.

**Seed data / accounts.** None. No scenario is user-facing, so this task needs no seed data, test accounts, flags or stub services. Everything runs inside `mix test` on the worktree's test database. Source `.env.worktree` for `DB_PORT` and never hard-code a port.

**Verification.** From the worktree root: `mix test apps/alchemy_core/test/notifier_outbound_receiver_test.exs apps/alchemy_core/test/notifier_outbound_frame_test.exs apps/alchemy_core/test/notifier_session_routes_test.exs apps/alchemy_core/test/dependency_graph_test.exs`, then `mix test`, `mix compile --warnings-as-errors`, and `mix format --check-formatted`. Take a Maestro lease before the full suite. The controller's later `qa` dispatch owns the mandated pre-PR full run. This plan changes no code or tests.

## Waves

- Wave 1: Task 1. Tests for S1–S10 are written first. S2, S5, S8 and S10 must fail on the base. S1, S3, S4 and S6 are characterization guards that may already pass. S7 and S9 are existing files that run unmodified.
- Wave 2: Task 2. Add the behaviour, adopt it in `Connection`, and route `Delivery` through it.

### Task 1. Write failing tests for outbound receiver scenarios S1–S10
**Role:** qa
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/notifier_outbound_receiver_test.exs
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10

Create `AlchemyCore.NotifierOutboundReceiverTest` (`use ExUnit.Case, async: false`). Build `%Delivery{}` values directly and call `Delivery.deliver(delivery, nil)`, in the same shape as `notifier_outbound_frame_test.exs`.

- **Call-trace helper.** For S1, S2 and S6, trace the calling process with `:erlang.trace(self(), true, [:call])` and `:erlang.trace_pattern({AlchemyCore.Connection, :push, 2}, true, [:local])`. Also trace the double's `push/2` the same way. Turn both off in `on_exit`. `Delivery` runs in the test process, so a `Connection.push/2` call shows up as a `{:trace, _, :call, {AlchemyCore.Connection, :push, _}}` message. S1 is the positive control, and S2/S6 assert that message never arrives.
- **S1.** `client = AlchemyCore.TestTransport.connect(opts)`, then `conn = TestTransport.conn_pid(client)`. Bind `conn`, deliver `%{"text" => "hello"}`, and assert `:ok`, the `Connection.push` trace with `{:text, "hello"}`, and the frame observed at the transport (use the TestTransport's existing received-data helper). The ack is the `:ok` return: `Worker` acks on `:ok`, and the existing worker suites already cover that.
- **S2.** Define `OutboundDouble` with `@behaviour Alchemy.Outbound`, whose `push(pid, frame)` sends `{:outbound_double, pid, frame}` to a test pid kept in the app env or a registered name. `Application.put_env(:alchemy_core, Alchemy.Outbound, OutboundDouble)`. Bind a plain `spawn`ed process that forwards anything it receives to the test as `{:unexpected, msg}`. Deliver, then assert `:ok`, `{:outbound_double, ^pid, {:text, "hello"}}`, no `Connection.push` trace, and no `{:unexpected, _}`.
- **S3.** Bind a spawned pid, kill it with `Process.exit(pid, :kill)` and wait for its `:DOWN`, then deliver. Assert `{:error, :closed_session}`. Two paths are acceptable: the binding was already cleared, or the push hit a dead pid. Use the default implementation.
- **S4.** Deliver to an unbound unique session and assert `{:error, :closed_session}`.
- **S5.** Configure a double whose `push/2` returns `{:error, :slow_client}`. Bind a live pid, deliver, and assert exactly `{:error, :slow_client}`, not `:closed_session`.
- **S6.** Configure the tracing double, subscribe to the EventBus `:command` topic the same way the inbound case in `notifier_session_routes_test.exs` does, and deliver an inbound `:command` row (`session_id`/`incarnation` nil). Assert the event was dispatched with `payload["queue_message_id"]`, and that neither a double message nor any `push` trace arrived.
- **S8.** `File.read!` `lib/alchemy/outbound.ex` and `lib/alchemy_core/connection.ex`, resolved from `__DIR__`, and refute that either contains `"Phoenix"`, `"AlchemyWeb"` or `"AlchemyRuntime"`. Also assert `Alchemy.Outbound.behaviour_info(:callbacks)` contains `{:push, 2}`, and that `AlchemyCore.Connection.module_info(:attributes)[:behaviour]` includes `Alchemy.Outbound`.
- **S10.** `File.read!` `lib/alchemy_core/notifier/delivery.ex` and refute that it contains `"Connection.push"`.
- **S7, S9.** Do not edit `dependency_graph_test.exs`, `notifier_outbound_frame_test.exs` or `notifier_session_routes_test.exs`. Name them in the file's header comment as the coverage for S7 and S9.

Run the new file and confirm it fails for the expected reasons, not because of compile errors in unrelated code. `OutboundDouble` references `Alchemy.Outbound`, which does not exist yet, so a compile warning or failure there is expected. Commit the test file only.

### Task 2. Add Alchemy.Outbound and route Delivery through it
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** Task 1
**Files:** apps/alchemy_core/lib/alchemy/outbound.ex, apps/alchemy_core/lib/alchemy_core/connection.ex, apps/alchemy_core/lib/alchemy_core/notifier/delivery.ex, apps/alchemy_core/lib/alchemy_core/notifier/session_routes.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10

1. Create `Alchemy.Outbound` with a moduledoc covering the contract (`push/2`, `{:error, :closed}` for a gone process, no exits), the config key `config :alchemy_core, Alchemy.Outbound, Module`, the default `AlchemyCore.Connection`, and the fact that the default's wire protocol is `GenServer.call(pid, {:push, frame})`. Add the `@callback push/2` and `impl/0` (runtime `Application.get_env/3`).
2. In `AlchemyCore.Connection`, add `@behaviour Alchemy.Outbound` and `@impl Alchemy.Outbound` on `push/2`. Leave the body, spec and doc as they are.
3. In `Delivery`'s outbound clause, replace `AlchemyCore.Connection.push(pid, frame)` with `Alchemy.Outbound.impl().push(pid, frame)` and keep the same three-way result mapping. Update the moduledoc sentence about `Connection.push/2` so it describes the outbound implementation, with `Connection` as the default. Make sure the literal `Connection.push` does not remain anywhere in the file, comments included.
4. In `SessionRoutes`, edit only the moduledoc: "lookup followed by `Connection.push/2`" becomes "lookup followed by the `Alchemy.Outbound` push". Make no code change.
5. Do not edit `Worker`, `mix.exs`, `config/*.exs` or any existing test. Run the verification commands from Global constraints, and fix the production code, not the tests, until all of S1–S10 pass.

The risk list in `qa-plan.md` (S8/S10 hardcode file paths) applies. If a reviewer asks for a file move or rename, update the paths in Task 1's file in the same change.
