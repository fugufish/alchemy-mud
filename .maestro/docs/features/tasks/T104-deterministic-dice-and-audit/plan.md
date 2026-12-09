# Plan: Deterministic dice and audit
**Status:** Approved
**Task:** T104 Deterministic dice and audit (#104)
**PRD:** GitHub issue #104@047a8f6

## Global constraints

Source of truth: issue #104, decision 4 of epic #18 ("Make rolls reproducible, and write the audit record before apply"), which summarizes the "Make rolls reproducible and auditable" section of the #18 architecture proposal, and the approved `qa-plan.md` at `bacecae` (S1–S10). Revised after architect review `20261209T221859-architect-ad5ce5` and reviewer review `20261209T221905-reviewer-0f82d9`, applying the controller's decisions. There is no UX document. Every scenario is an automated backend ExUnit test in `apps/alchemy_core/test`. The only setup is this task's committed migration. `Alchemy.TestSupport.setup_database!/1` in `test_helper.exs`, and `mix alchemy.migrate` in other environments, apply it. QA setup is `true`. No seed data, accounts, flags, or manual steps are needed.

**Verified project facts (main at `047a8f6`).** `Alchemy.Ruleset` declares pure `resolve(intent, snapshot, roll_context)`. `AlchemyCore.Ruleset.resolve/3` checks the intent against the boot-selected registration and normalizes the result to `%Alchemy.Ruleset.Resolution{outcome, change_requests, events}`. `roll_context` is an opaque `map()` passed through unchanged. Intents carry `action: %{id, version}`, `ruleset_id`, `ruleset_version`, `content_version`, and optional `actor`/`target`. `AlchemyCore.EventBus.dispatch/2` to `target: {:entity, id}` runs `handle_event/2` in the ready `AlchemyCore.Entity.Server`, **then** runs matching sync subscriptions. It returns `{:ok, event, [{{:entity, id}, reply} | _]}`, or one of these errors: `{:error, %HandlerError{}}` (a sync subscriber failed after the entity callback already ran), `:entity_not_found`, `:entity_restarting`, `:timeout` (the event may still be handled), `:nested_dispatch`, and others. Entity IDs are UUIDv7 strings (`AlchemyCore.Entity.Id`). Core migrations in `apps/alchemy_core/priv/repo/migrations` run through `AlchemyCore.Migrator`. Components are stored as `:map` (jsonb). The test suite uses the Ecto SQL sandbox in manual mode. `EntityHelpers.setup_lifecycle!/0` opens a shared sandbox owner for entity processes. `ruleset_neutrality_test.exs` scans the core ruleset sources, including `lib/alchemy/ruleset/resolution.ex`, for Open Legend vocabulary. ExUnit's `async` setting is per module.

**Boundaries.** T104 does not change supervision (`AlchemyCore.Application`, `EntitySupervisor`, `Entity.Branch`, `Entity.Server`), the component store (`Entity.Store`, `Alchemy.Entity.Components`), the event bus, plugin loading, or ruleset selection. The entity handler (`Alchemy.Entity.handle_event/2`, run by the #21 `Entity.Server`) stays the sole applier of change requests. T104 adds no parallel apply step and never calls `Components.put/update/delete` or `Store.save`. Core contains no Open Legend dice tables, attacks, damage, or vocabulary. Dice docs must avoid the words that `ruleset_neutrality_test.exs` forbids. The following are out of scope: audit-row retention, raw-seed access (an open #18 decision), multi-entity apply, reconciliation (#108/#22), an outbox, exactly-once delivery, and durable-apply acknowledgement (#22).

### Dice API

`Alchemy.Dice` is pure and serves plugin rulesets, including T107 and T109. All dice modules live under `apps/alchemy_core/lib/alchemy/dice*`. They use no processes, no application env, and no I/O except `Rng.new/0`.

**RNG, pinned completely.** `%Alchemy.Dice.Rng{algorithm: :xoshiro256ss, version: 1, seed: <<_::256>>, state: {s0, s1, s2, s3}}`. It is implemented in Elixir and makes no `:rand` call, so OTP upgrades cannot change replay. Any change to the steps below bumps `version`.
- **Seeding.** `Rng.seed(seed)` requires exactly 32 bytes. The state is the seed read as **four unsigned 64-bit little-endian words** in byte order: `<<s0::little-64, s1::little-64, s2::little-64, s3::little-64>> = seed`. There is no splitmix64 expansion.
- **All-zero state.** An all-zero seed is invalid for xoshiro, so `seed/1` raises `ArgumentError`. A seed that is not 32 bytes raises `ArgumentError` too.
- **`Rng.new/0`.** This is the production default. It draws `:crypto.strong_rand_bytes(32)`, redraws if the result is all zero, and calls `seed/1`. It is the only impure function.
- **`Rng.next64(rng) :: {0..2^64-1, Rng.t()}`.** This is xoshiro256\*\* 1.0, with all arithmetic mod 2^64 and `rotl(x, k) = (x <<< k ||| x >>> (64 - k)) mod 2^64`:
  1. `result = rotl(s1 * 5, 7) * 9`, then `t = s1 <<< 17`.
  2. `s2 ^= s0`, then `s3 ^= s1`, then `s1 ^= s2`, then `s0 ^= s3`, then `s2 ^= t`.
  3. `s3 = rotl(s3, 45)`.
- **`Rng.uniform(rng, n) :: {1..n, Rng.t()}` for `n` in `1..1_000_000`.** This is exact rejection sampling:
  1. Let `limit = 2^64 - rem(2^64, n)`.
  2. Draw `x` with `next64`. If `x >= limit`, discard it and draw again.
  3. Otherwise return `rem(x, n) + 1`.

  With `n = 1`, every draw is accepted. Each face therefore consumes at least one `next64` draw.
- **`Rng.describe(rng) :: %{algorithm: :xoshiro256ss, version: 1, seed: binary}`.**
- **`Rng.current() :: %{algorithm: :xoshiro256ss, version: 1}`.** This names the algorithm and version this build implements. Replay checks it.
- **`Rng.validate_seed(seed) :: :ok | {:error, :invalid_seed_size | :all_zero_seed}`.** This is the non-raising check that `seed/1` also uses.

**Roll API.** `Alchemy.Dice.roll(request, rng) :: {Alchemy.Dice.Roll.t(), Rng.t(), Alchemy.Dice.Trace.t()} | {:error, Alchemy.Dice.Error.t()}`. Success is the bare 3-tuple required by AC1. `request` is a plain map, or `%Alchemy.Dice.Request{}` from `Request.new/1`. It stays a simple documented map for T107/T109:

```elixir
%{
  groups: [%{count: pos_integer, sides: pos_integer, explode: boolean \\ false, advantage: integer \\ 0}],
  modifiers: [%{source: atom | String.t(), value: integer}] \\ [],
  target: integer | nil \\ nil,
  context: %{ruleset_version: pos_integer, action_id: String.t(), actor_id: term}
}
```

**Input limits.** Validation runs before any draw. A violation returns `{:error, %Alchemy.Dice.Error{reason: :invalid_request, field: field, detail: offending_value}}` and draws nothing.

| `field` | Valid values |
|---|---|
| `:groups` | 1–16 group maps |
| `:count` | integer 1–100 |
| `:sides` | integer 1–1_000_000, within `Rng.uniform/2`'s domain |
| `:explode` | boolean |
| `:advantage` | integer −100..100 |
| `:modifiers` | a list of 0–32 maps; each `value` is an integer −1_000_000..1_000_000, and each `source` is an atom or a binary of at most 64 bytes |
| `:target` | `nil` or an integer −1_000_000_000..1_000_000_000 |
| `:context` | `ruleset_version` is a positive integer, `action_id` is a binary, and `actor_id` is present |

**Semantics, all indexes 0-based.**
- **Draw order.** Groups are rolled in list order. Within a group, `count + abs(advantage)` dice are rolled in index order. Each die's first face is drawn, then its whole explosion chain, before the next die.
- **Explosion.** With `explode: true`, a face equal to `sides` draws another face, which is appended to the die's `faces`. Its `value` is the sum of its faces.
- **Advantage.** `advantage > 0` keeps the `count` dice with the highest value. `advantage < 0` keeps the `count` dice with the lowest value. **Ties go to the lower index**: rank by `{-value, index}` for advantage and by `{value, index}` for disadvantage. `kept` flags are reported in roll order.
- **Total and outcome.** The total is the sum of the kept die values plus every modifier. `outcome` is `:success` when `total >= target`, `:failure` when it is lower, and `:none` when there is no target. The result is `%Roll{total, outcome}`.

Ruleset-specific rules, such as score-0 handling, belong to T109.

**Explosion bound.** `Alchemy.Dice.max_explosions/0` returns `100`, the documented maximum number of explosions in one die's chain. If a die has already exploded 100 times and its last face equals `sides`, `roll/2` returns `{:error, %Alchemy.Dice.Error{reason: :explosion_limit_exceeded, limit: 100, group: g, die: d}}`. That error carries no total, roll, or trace, and nothing is truncated or substituted. A `sides: 1, explode: true` group always exceeds the bound, whatever the seed.

**Trace.** `%Alchemy.Dice.Trace{}` covers AC2:
- `ruleset_version`, `action_id`, and `actor_id`, copied from `context`
- `rng: Rng.describe(input_rng)`
- `groups: [%{sides, count, advantage: %{choice: :advantage | :disadvantage | :none, extra: non_neg_integer}, dice: [%{faces, value, kept}]}]`
- `explosions: [%{group, die, face}]`, one entry per extra face
- `modifiers`
- `running_totals: [%{step: {:die, g, d} | {:modifier, i}, value, total}]`, listing kept dice in roll order and then modifiers
- `total`, `target`, and `outcome`

`Trace.to_map/1` returns a JSON-safe map for persistence.

**Golden vectors.** These were computed with an independent reference implementation of the algorithm above. That reference reproduces the published xoshiro256\*\* outputs for state {1, 2, 3, 4}.
- **KAT-1 (algorithm).** The seed is `<<1::little-64, 2::little-64, 3::little-64, 4::little-64>>`. Four `next64` calls give `11520, 0, 1509978240, 1215971899390074240`.
- **KAT-2 (seeding).** The seed is `:binary.list_to_bin(Enum.to_list(0..31))`. Four `next64` calls give `13557399450712487245, 2706373525000986293, 88962455226424365, 6983253530562599197`. The state after them is `{6855048917700326174, 1545119199433181481, 8654012874410023483, 13566507328401951058}`.
- **KAT-3 (roll).** The seed is KAT-2's, with this request:

  ```elixir
  %{
    groups: [%{count: 2, sides: 6, explode: true, advantage: 1}, %{count: 1, sides: 20}],
    modifiers: [%{source: :bonus, value: 3}],
    target: 15,
    context: %{ruleset_version: 1, action_id: "00000000-0000-0000-0000-000000000001", actor_id: "actor-1"}
  }
  ```

  The expected result:
  - **Group 0.** `advantage: %{choice: :advantage, extra: 1}`. Its dice are `[%{faces: [2], value: 2, kept: true}, %{faces: [6, 4], value: 10, kept: true}, %{faces: [2], value: 2, kept: false}]`. Die 2 ties die 0 at 2 and is dropped, because ties go to the lower index.
  - **Group 1.** `advantage: %{choice: :none, extra: 0}`. Its dice are `[%{faces: [6], value: 6, kept: true}]`.
  - **Explosions.** `[%{group: 0, die: 1, face: 4}]`.
  - **Running totals.** `{:die,0,0}` 2→2, `{:die,0,1}` 10→12, `{:die,1,0}` 6→18, `{:modifier,0}` 3→21.
  - **Roll.** `total: 21`, `outcome: :success`.
  - **Next state.** `{17732555862507795301, 3623816369519206412, 11261338571069188389, 4350933251529279}`.

**No global `:rand`.** No dice or action module calls `:rand.*`, `Enum.random`, `Enum.shuffle`, or `Enum.take_random`, or uses the process dictionary for RNG. S10 statically scans `lib/alchemy/dice.ex`, `lib/alchemy/dice/**/*.ex`, `lib/alchemy_core/action.ex`, `lib/alchemy_core/action/**/*.ex`, and `lib/alchemy_core/action_audit.ex`, after asserting that those paths exist.

### Ruleset contract addition (backwards compatible)

`Alchemy.Ruleset.Resolution` gains `traces: []`, the `Alchemy.Dice.Trace.t()` list of the ruleset's rolls in order. `AlchemyCore.Ruleset.normalize_resolution/2` keeps an optional `:traces` key from the plain-map form and defaults it to `[]`. The facade gains `active_version/0 :: {:ok, %{ruleset_id, ruleset_version, content_version}} | {:error, Error.t()}`, which reads the same active registration. `resolve/3`'s signature, its intent checks, and the `roll_context` pass-through do not change. The `Alchemy.Ruleset` moduledoc documents the roll context that T104 supplies: `%{rng: Rng.t(), action_id: String.t(), actor_id: term, ruleset_id: atom, ruleset_version: pos_integer}`. A ruleset threads `rng` through successive `Alchemy.Dice.roll/2` calls. The `Resolution` moduledoc wording becomes: "the entity handler that receives the resolution is the sole applier". Existing T105 tests must stay green.

### Audit table

The table is `action_audits`, created by migration `apps/alchemy_core/priv/repo/migrations/20261209120000_create_action_audits.exs` with a reversible `change/0`.

| Column | Type and constraints | Contents |
|---|---|---|
| `id` | `uuid`, primary key | |
| `idempotency_key` | `text`, not null, **unique index** | |
| `action_id` | `uuid`, not null, unique | |
| `actor_id` | `text`, not null | |
| `apply_to_id` | `text`, not null | |
| `ruleset_id` | `text`, not null | |
| `ruleset_version` | `integer`, not null | |
| `content_version` | `integer`, not null | |
| `action_kind` | `text`, not null | |
| `action_kind_version` | `integer`, not null | |
| `rng_algorithm` | `text`, not null | |
| `rng_version` | `integer`, not null | |
| `seed` | `bytea`, not null | |
| `trace` | `jsonb`, not null | `%{rng, rolls: [Trace.to_map/1], outcome}` |
| `outcome` | `jsonb`, not null | |
| `resolution` | `bytea`, not null | `term_to_binary` of the `%Resolution{}` |
| `replay_input` | `bytea`, not null | `term_to_binary(%{intent, snapshot})`, exactly as captured |
| `status` | `text`, not null, default `'unapplied'`, check `IN ('unapplied','applied')` | |
| `dispatch_attempts` | `integer`, not null, default `0` | |
| `dispatched_at` | `timestamptz` | |
| `last_error` | `text` | |
| `applied_at` | `timestamptz` | |
| `inserted_at`, `updated_at` | `timestamptz` | |

- **Partial index.** A partial index covers `status = 'unapplied'`. Its use by #108 is an **unconfirmed assumption**.
- **Decoding.** Binary columns are decoded with `:erlang.binary_to_term(bin, [:safe])`.
- **JSON-safe encoding.** `AlchemyCore.ActionAudit.json_safe/1` is deterministic. Atoms other than `nil`, `true`, and `false` become strings; tuples become lists; structs become maps without `__struct__`; map keys become strings; and non-UTF-8 binaries, including the seed, become lowercase hex.

**Row states.**
- **Fresh.** `unapplied` with `dispatch_attempts = 0`.
- **Applied.** `applied`.
- **Needs reconciliation.** `unapplied` with `dispatch_attempts > 0`. This row is never re-dispatched by T104.

**What `applied` means.** `applied` means the entity handler **acknowledged the dispatch in memory**: the `{{:entity, id}, reply}` result was `:ok` or `{:ok, _}`, and the whole dispatch returned `{:ok, _, _}`. It does **not** mean the entity's components were durably flushed. A crash before the next flush can lose the change even though the row says `applied`. A durable-apply acknowledgement belongs to #22, and T104 adds no durable-ack path.

### Action pipeline

`AlchemyCore.Action` is the only new runtime path.

**`perform(intent, snapshot, opts)` options.**
- `:idempotency_key` is required and must be a non-empty binary.
- `:seed` is an optional 32 bytes.
- `:resolver` is a module exporting `resolve/3` (returning `{:ok, %Resolution{}} | {:error, term}`) and `active_version/0`. The default is `AlchemyCore.Ruleset`.
- `:apply_to` defaults to `intent.actor`.
- `:repo` defaults to `Alchemy.Repo`.
- `:dispatch_timeout` sets the dispatch timeout.

**Seeding.**
- **Default.** With no `:seed`, `perform` calls `Rng.new/0` (secure, 32 bytes) and persists that RNG's `.seed`.
- **Injected.** With `seed: bin`, it calls `Rng.seed(bin)` and persists `bin`.
- **Replay.** Replay always uses `Rng.seed(stored_seed)`.

**`perform` steps, in this order:**
1. Validate the options. `intent.actor` is required and is stored as `actor_id`. A binary is stored as is; any other term is stored as `inspect/1`. An injected `:seed` is checked with `Rng.validate_seed/1`: it must be a 32-byte binary that is not all zero. An invalid seed, or one that is not a binary, returns `{:error, %Action.Error{reason: :invalid_options, detail: {:seed, reason}}}`. That happens before any resolve, audit insert, or dispatch, and `perform/3` never raises on a bad seed.
2. If a row already exists for the key, do not resolve again; delegate to `apply/2`.
3. Build the RNG as described under Seeding. Generate `action_id` with `Ecto.UUID.generate/0`, build `roll_context`, and call `resolver.resolve(intent, snapshot, roll_context)`. On error, return `%Action.Error{reason: :resolve_failed}` and write no row.
4. **Insert the audit row synchronously** inside `repo.transaction/1`, which is a savepoint under the sandbox, with `on_conflict: :nothing, conflict_target: :idempotency_key`. If the insert raises or returns an error, return `{:error, %Action.Error{reason: :audit_insert_failed, action_id, actor_id, detail}}`. **Nothing is dispatched.** A lost conflict race falls through to `apply/2`.
5. Call `apply/2`.

**`apply(idempotency_key, opts)`.** No DB transaction or lock is held across the entity call.
1. **Claim.** In one `repo.transaction/1`, lock the row `FOR UPDATE`.
   - If the row is `applied`, return `{:ok, :already_applied, record}` and write nothing.
   - If it is `unapplied` with `dispatch_attempts > 0`, return `{:error, %Action.Error{reason: :needs_reconciliation, action_id, actor_id, record}}`. Write nothing and do not dispatch. Reconciliation belongs to #22.
   - Otherwise set `dispatch_attempts = 1` and `dispatched_at = now`, then commit.
   - If this claim transaction fails, return `:audit_update_failed`. There has been no dispatch.
2. **Dispatch.** Decode the resolution and call `EventBus.dispatch/2` with an `Alchemy.Event`:
   - `type: :action_apply`, `schema_version: 1`, `source: AlchemyCore.Action`
   - `target: {:entity, apply_to_id}`
   - `payload: %{idempotency_key, action_id, actor_id, outcome, change_requests, events}`
3. **Settle.**
   - If the dispatch is acknowledged (see "What `applied` means"), update the row with `WHERE status = 'unapplied'` to `status: "applied"` and set `applied_at`. Return `{:ok, record}`.
   - If the dispatch fails in any way, write only `last_error` (`inspect(reason)`) and keep `unapplied`. The failures include an entity error, a timeout, a sync subscriber's `HandlerError` after the entity callback ran, and an `{:error, _}` reply. Return `{:error, %Action.Error{reason: :dispatch_failed, action_id, actor_id, detail, record}}`.

   A failed dispatch is ambiguous, because the change may already have been applied. The recorded attempt therefore makes every later `apply/2` return `:needs_reconciliation` instead of re-dispatching.

**`replay(idempotency_key | record, opts)`.**
1. **RNG gate.** Compare the stored `rng_algorithm` and `rng_version` with `Rng.current/0`. On a mismatch, return `{:error, %Action.Error{reason: :rng_version_unavailable, action_id, actor_id, detail: %{stored, current}}}`, without seeding or resolving. Only the current algorithm and version can be replayed; T104 keeps no older RNG implementations.
2. **Ruleset gate.** Call `resolver.active_version/0`. If the stored `ruleset_id`, `ruleset_version`, or `content_version` differs from the current ones, or there is no active ruleset, return `{:error, %Action.Error{reason: :ruleset_version_unavailable, action_id, actor_id, detail: %{stored, current}}}` without resolving.
3. Otherwise decode `replay_input` and call `resolver.resolve(stored_intent, stored_snapshot, roll_context)`. The roll context is rebuilt from `Rng.seed(stored_seed)`, `action_id`, `actor_id`, and the ruleset fields.
4. Return `{:ok, %{outcome: json_safe, trace: json_safe}}`, built with the same encoder as `perform`.

**Errors.** `Action.Error` has the fields `reason`, `action_id`, `actor_id`, `idempotency_key`, `detail`, and optional `record`. Its `reason` atoms are `:invalid_options`, `:resolve_failed`, `:audit_insert_failed`, `:audit_update_failed`, `:dispatch_failed`, `:needs_reconciliation`, `:rng_version_unavailable`, and `:ruleset_version_unavailable`, and the moduledoc documents each one. T104 adds no production caller. T109 and command work call `perform/3` from outside entity handlers.

**Rejected:**
- a process-global or `:rand`-backed RNG
- splitmix64 seed expansion
- the event bus as the audit trail
- applying change requests in `AlchemyCore.Action` or the facade
- changing `Entity.Server` to add an apply call
- holding a DB lock across the entity call
- automatically re-dispatching after an ambiguous failure
- replaying against a different ruleset version or RNG algorithm or version
- storing the trace only as an Erlang term
- dispatching before the insert commits
- an exactly-once outbox (#22)

## Waves

Wave 1 is Task 1 alone. It writes failing tests for all ten scenarios.

Wave 2 runs Task 2 (pure dice) and Task 3 (migration and audit schema) in parallel. Their file sets are disjoint and neither depends on the other.

Wave 3 is Task 4, the action pipeline and the ruleset contract addition. It needs both Wave 2 tasks.

Leave Task 1's assertions intact. Implementation tasks may only fix fixture mistakes that are proven to be wrong against this plan. The golden vectors are normative, so an implementation that disagrees with them is wrong. Run `mix test` after Wave 3.

### Task 1. Write failing tests for every approved scenario
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/dice_determinism_test.exs, apps/alchemy_core/test/dice_trace_test.exs, apps/alchemy_core/test/dice_explosion_bound_test.exs, apps/alchemy_core/test/dice_seed_source_test.exs, apps/alchemy_core/test/dice_rng_neutrality_test.exs, apps/alchemy_core/test/roll_audit_apply_test.exs, apps/alchemy_core/test/roll_audit_idempotency_test.exs, apps/alchemy_core/test/roll_audit_dispatch_failure_test.exs, apps/alchemy_core/test/roll_replay_test.exs, apps/alchemy_core/test/support/roll_fixtures.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10

Use exactly the QA plan's file names and test names, and pin the API, shapes, limits, and golden vectors in Global constraints.

**Compiling while red.** The modules do not exist yet, so the suite must still compile. Do not write struct literals or struct patterns for `Alchemy.Dice.*`, `AlchemyCore.Action*`, or `AlchemyCore.ActionAudit`. Call them through module attributes or `apply/3`, following the precedent in `test/support/entity_helpers.ex`, and match on plain maps and fields.

**Async, per module.**
- `dice_determinism_test.exs`, `dice_trace_test.exs`, `dice_explosion_bound_test.exs`, and `dice_rng_neutrality_test.exs` are each one `async: true` module with no DB.
- `dice_seed_source_test.exs` is **one `async: false` module**, because its `Action` half uses the DB and entity fixtures.
- Every `roll_audit_*` and `roll_replay` module is `async: false`.

**Dice tests.**
- **S1.**
  - **Golden vectors.** Assert KAT-1 and KAT-2 through `Rng.seed/1` and `Rng.next64/1`, and assert KAT-3's exact roll, trace fields, and next state.
  - **Repeat.** Roll a richer request twice from the same fixed seed and assert that the roll, the full trace, and `next_state` are equal. The request uses two groups, explosions, advantage on one group, disadvantage on another, modifiers, and a target.
  - **Seed sensitivity.** A different seed changes the next state.
- **S2.**
  - **Every field.** Use KAT-3, which has an explosion, an advantage choice with a tie, a modifier, and a target. Assert every trace field listed in Global constraints, including the `rng` algorithm, version, and seed.
  - **Disadvantage.** Add a fixed-seed check of disadvantage's `choice: :disadvantage` and its kept flags.
  - **Invalid input.** Add one case per input-limit field: an out-of-range `sides`, `count`, `advantage`, `groups`, `modifiers`, and `target` each return `{:error, %{reason: :invalid_request, field: field}}`.
- **S3.** Use `%{count: 1, sides: 1, explode: true}`. Assert `{:error, %{reason: :explosion_limit_exceeded, limit: limit}}` with `limit == Alchemy.Dice.max_explosions()`. Assert the result is a 2-tuple with no total, roll, or trace. As a control, assert that an ordinary exploding `sides: 6` roll from the same seed succeeds.
- **S9.**
  - **Secure default.** Two `Rng.new()` calls yield different, non-zero 32-byte seeds.
  - **Source.** The source of `rng.ex` calls `:crypto.strong_rand_bytes`.
  - **Injected seed.** `Rng.seed(fixed).seed == fixed`, and `Rng.seed/1` raises on an all-zero seed or one that is not 32 bytes.
  - **Invalid injected seed through `Action`.** `perform/3` with `seed: <<0::256>>`, `seed: <<1, 2, 3>>`, or `seed: :not_a_binary` returns `{:error, %{reason: :invalid_options}}` and does not raise. The stub resolver's `resolve/3` was not called (checked with its message), there are zero audit rows for the key, and the entity received no `{:applied, _}` message.
  - **Through `Action`.** `perform/3` without `:seed` stores two different 32-byte seeds across two runs, and `seed: fixed` stores `fixed`.
- **S10.** Statically scan the listed paths, after asserting they exist, in the style of `ruleset_neutrality_test.exs`.

**Audit fixtures.** All audit modules use `EntityHelpers.setup_lifecycle!/0` for the shared sandbox. `roll_fixtures.ex` defines:
- **Stub resolver.** `resolve/3` rolls once with `Alchemy.Dice.roll/2` using `roll_context.rng` and its context fields. It returns `struct(Alchemy.Ruleset.Resolution, outcome: ..., traces: [trace], change_requests: [%{op: :put, component: <fixture component>, data: %{...}}])`. `active_version/0` returns `{:ok, %{ruleset_id: :stub, ruleset_version: 1, content_version: 1}}`.
- **Mismatched resolver.** A second stub that is identical except that `active_version/0` reports `ruleset_version: 2`.
- **Fixture entity.** Its `handle_event/2` for `type: :action_apply` applies each change request through `Alchemy.Entity.Components`, counts applications in its state, sends `{:applied, idempotency_key}` to a test pid passed in attach data, and replies `:ok`.

Attach the entity with `EntityHelpers.attach!/4`, and clean up with `on_exit`.

**Audit scenarios.**
- **S4.** Put it in its **own `async: false` module** inside `roll_audit_apply_test.exs` (for example, `AlchemyCore.RollAuditInsertFailureTest`), separate from the S5 module. That keeps the QA path and test name and isolates the DDL lock.
  - **Forced fault.** Force a real insert fault inside the test's sandbox transaction with `ALTER TABLE action_audits ADD CONSTRAINT t104_force_fail CHECK (false) NOT VALID`. The sandbox rolls it back.
  - **Assertions.** `{:error, %{reason: :audit_insert_failed}}`, no `{:applied, _}` message, the component unchanged, and zero rows for the key.
- **S5.** `status == "applied"`, `dispatch_attempts == 1`, `applied_at` is set, and the component has changed.
- **S6.** Call `apply/2`, then `perform/3` again with the same key. Assert `{:ok, :already_applied, _}`, exactly one `{:applied, key}` message, an application count of 1, and the row unchanged field for field, including `updated_at`.
- **S7a.** Detach the target entity before `perform` (`:entity_not_found`). Read the persisted row: `status == "unapplied"`, `dispatch_attempts == 1`, `last_error` is set, and its `action_id` and `actor_id` match the error.
- **S7b, ambiguous dispatch.** Add an extra test in `roll_audit_dispatch_failure_test.exs`.
  - **Setup.** Subscribe a `mode: :sync` runtime handler through `AlchemyCore.EventBus.subscribe/1` with `filter: %{type: :action_apply, target: {:entity, id}}`. The handler fails, and is unsubscribed in `on_exit`.
  - **Callback ran.** `perform/3` returns `{:error, %{reason: :dispatch_failed}}`, and the entity callback ran: one `{:applied, key}` message.
  - **Row state.** The row is `unapplied`, with `dispatch_attempts == 1` and `last_error` set.
  - **Second apply.** A second `apply/2` returns `{:error, %{reason: :needs_reconciliation}}`, sends no second `{:applied, key}`, and leaves the row unchanged.
- **S8.**
  - **Replay matches.** Read the stored row and call `Action.replay/2` with the stub resolver. Its `outcome` and `trace` equal the row's columns. Replay must use the row's stored `replay_input`, not a rebuilt snapshot.
  - **Version mismatch.** Replay with the mismatched resolver returns `{:error, %{reason: :ruleset_version_unavailable}}`. Show that `resolve/3` was not called, for example with a message the stub sends from `resolve/3`.
  - **RNG mismatch.** Perform with the stub resolver, then change the stored row's `rng_version` to `2` (and, in a second case, `rng_algorithm` to `"other"`) with `Repo.update_all` inside the sandbox. `Action.replay/2` returns `{:error, %{reason: :rng_version_unavailable}}`, and `resolve/3` is not called.

Write no production code.

### Task 2. Implement the pure dice API, RNG, trace, and explosion bound
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy/dice.ex, apps/alchemy_core/lib/alchemy/dice/rng.ex, apps/alchemy_core/lib/alchemy/dice/request.ex, apps/alchemy_core/lib/alchemy/dice/roll.ex, apps/alchemy_core/lib/alchemy/dice/trace.ex, apps/alchemy_core/lib/alchemy/dice/error.ex
**Covers:** S1, S2, S3, S9, S10

Implement the dice API exactly as pinned in Global constraints:
- **`Rng`.** Little-endian seed words, all-zero rejection, xoshiro256\*\* 1.0 `next64` with explicit `band(_, 0xFFFF_FFFF_FFFF_FFFF)` masking, rejection-sampling `uniform/2`, `new/0` drawing from `:crypto.strong_rand_bytes(32)`, `describe/1`, `current/0`, and the non-raising `validate_seed/1`.
- **`Request.new/1`.** All input limits, returning `:invalid_request` and the `field` before any draw.
- **`roll/2`.** The draw order, explosions, the tie rule (lower index wins), modifiers, running totals, target outcome, and the `max_explosions/0` bound of 100.
- **`Trace`.** The struct and `to_map/1`.

KAT-1, KAT-2, and KAT-3 must pass unchanged.

Moduledocs must state:
- the algorithm, the seed word order, the rejection method, and the version, and that a change to any of them bumps `version` and invalidates replay of older records
- the request map shape and its limits
- the tie rule
- the bound and its error

Use no `:rand`, `Enum.random`/`shuffle`/`take_random`, process dictionary, or application env. Avoid the Open Legend vocabulary that `ruleset_neutrality_test.exs` forbids. Run the S1, S2, S3, and S10 test files. S9's `Rng` assertions must pass; its `Action` assertions wait for Task 4.

### Task 3. Add the action audit migration and schema
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/priv/repo/migrations/20261209120000_create_action_audits.exs, apps/alchemy_core/lib/alchemy_core/action_audit.ex
**Covers:** S5, S6, S7

Create the `action_audits` table exactly as listed in Global constraints:
- every column, including `dispatch_attempts` and `dispatched_at`
- the status check constraint
- unique indexes on `idempotency_key` and `action_id`
- a partial index on unapplied rows
- a reversible `change/0`

`AlchemyCore.ActionAudit` is the Ecto schema (`@primary_key {:id, :binary_id, autogenerate: true}`, `timestamps(type: :utc_datetime_usec)`) plus repo-parameterized helpers:
- **`insert(repo, attrs)`.** It runs in `repo.transaction/1` with `on_conflict: :nothing, conflict_target: :idempotency_key`. It returns `{:ok, record} | {:ok, :conflict} | {:error, reason}` and rescues DB exceptions.
- **`get_by_key(repo, key)`.**
- **`claim_for_dispatch(repo, key)`.** In one transaction it locks the row `FOR UPDATE` and returns `{:ok, :claimed, record}`, `{:ok, :already_applied, record}`, `{:ok, :needs_reconciliation, record}`, or `{:error, reason}`. On a fresh row it sets `dispatch_attempts = 1` and `dispatched_at`.
- **`mark_applied(repo, record)`.** A conditional update on `status = 'unapplied'`.
- **`record_error(repo, record, reason)`.** It never changes `status` or `dispatch_attempts`.
- **`json_safe/1`, `encode_term/1`, and `decode_term/1`.** `decode_term/1` uses `[:safe]`.

Do not edit existing migrations, `Alchemy.Repo`, or test support. Confirm that `mix test` migrates cleanly from an empty test DB and that `mix alchemy.rollback` reverses the new version. The audit scenarios turn green only after Task 4.

### Task 4. Implement the audited action pipeline and roll-context contract
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2, 3
**Files:** apps/alchemy_core/lib/alchemy_core/action.ex, apps/alchemy_core/lib/alchemy_core/action/error.ex, apps/alchemy_core/lib/alchemy/ruleset/resolution.ex, apps/alchemy_core/lib/alchemy/ruleset.ex, apps/alchemy_core/lib/alchemy_core/ruleset.ex
**Covers:** S4, S5, S6, S7, S8, S9, S10

Implement `AlchemyCore.Action.perform/3`, `apply/2`, and `replay/2`, and `AlchemyCore.Action.Error`, in the order and with the semantics in Global constraints:
- **Seeding.** Default `Rng.new/0`, storing its `.seed`; `seed:` is checked with `Rng.validate_seed/1` first. An invalid seed returns `:invalid_options` before resolve or insert. A valid seed goes through `Rng.seed/1`.
- **Before the insert.** The existing-key short circuit, then resolve.
- **Insert.** A synchronous transactional insert, with no dispatch on failure.
- **Claim.** A committed claim that records the attempt, with no lock held during dispatch.
- **Dispatch outcomes.** An acknowledged dispatch marks the row applied. Any failed dispatch records only `last_error`. `:needs_reconciliation` is returned, without re-dispatching, for any `unapplied` row with a prior attempt.
- **Replay.** The RNG gate against `Rng.current/0`, returning `:rng_version_unavailable`, then the ruleset-version gate through `resolver.active_version/0`, returning `:ruleset_version_unavailable`, then a replay from the stored `replay_input`, seed, and IDs, with the same JSON-safe encoding.

Dispatch only through `AlchemyCore.EventBus.dispatch/2` to `{:entity, apply_to_id}`. Never call `Components` or `Store`.

**Contract modules.**
- Add `traces: []` to `Alchemy.Ruleset.Resolution`.
- Keep the optional `:traces` key in `AlchemyCore.Ruleset.normalize_resolution/2`.
- Add `AlchemyCore.Ruleset.active_version/0`.
- Document the roll-context keys in the `Alchemy.Ruleset` moduledoc.
- Update the sole-applier wording.
- Document the meaning of `applied` (in-memory acknowledgement, not a durable flush) in the `AlchemyCore.Action` moduledoc.
- Do not change `resolve/3`'s checks or signature, and keep the neutrality scan's forbidden words out.

Run every T104 test file, `ruleset_facade_test.exs`, and `ruleset_neutrality_test.exs`, then the full `mix test`.

## Risks

- **`applied` is an in-memory acknowledgement, not durability.** A durable entity can acknowledge the dispatch and then crash before its next flush. The row says `applied`, but the component change is lost. A durable-apply acknowledgement and recovery belong to #22, and T104 adds no flush-on-apply path.
- **Ambiguous dispatch is parked, not retried.** The entity callback runs before sync subscribers, and a timeout may still be handled. So `dispatch_failed` (and a crash or a failed `mark_applied` after a successful dispatch) can leave a row `unapplied` whose change was actually applied. T104 records the attempt and refuses to re-dispatch (`:needs_reconciliation`), which rules out a double apply. Such rows stay parked until #22/#108 reconciliation exists; that reconciliation path is an **unconfirmed assumption**. Rows that failed cleanly (for example, `:entity_not_found`) are parked the same way, because T104 does not tell failure kinds apart.
- **Single applying entity.** All change requests go to one `apply_to` entity. Change requests that span attacker and target need either multi-entity apply or entity-to-entity events. T109 decides.
- **Replay only against the current ruleset version.** `replay/2` uses the currently registered ruleset and refuses a mismatch with `:ruleset_version_unavailable`. Replaying historic records across deployments assumes the old ruleset version stays available, either loaded side by side or through a tooling build. That assumption is unconfirmed and belongs to later audit tooling.
- **Replay data sensitivity.** `seed` and `replay_input` (the full snapshot) are stored in clear. Retention and access remain the open #18 decision.
- **Algorithm pinning.** Replay depends on `rng_algorithm` and `rng_version`. The KAT-1, KAT-2, and KAT-3 golden vectors catch any drift in the implementation. A deliberate algorithm change must bump `version`. Until older implementations are kept, `replay/2` refuses rows from another RNG algorithm or version with `:rng_version_unavailable` and never replays them with the wrong generator.
- **Trace in the contract.** Traces come from the ruleset through `Resolution.traces`. A ruleset that rolls without returning its traces produces an incomplete audit trace. T109 should assert that the traces are complete.
- **Sandbox fault injection (S4).** The `CHECK (false) NOT VALID` DDL is isolated in its own non-async module. The insert must run in `repo.transaction/1`, which becomes a savepoint, so the aborted statement does not poison the test transaction before the assertions run.
