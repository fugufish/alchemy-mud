# Plan: Deterministic dice and audit
**Status:** Draft
**Task:** T104 Deterministic dice and audit (#104)
**PRD:** GitHub issue #104@047a8f6

## Global constraints

Source of truth: issue #104, decision 4 of epic #18 ("Make rolls reproducible, and write the audit record before apply"), which summarizes the "Make rolls reproducible and auditable" section of the #18 architecture proposal, and the approved `qa-plan.md` at `bacecae` (S1–S10). There is no UX document. Every scenario is an automated backend ExUnit test in `apps/alchemy_core/test`. The only setup is this task's committed migration. `Alchemy.TestSupport.setup_database!/1` in `test_helper.exs`, and `mix alchemy.migrate` in other environments, apply it. QA setup is `true`. No seed data, accounts, flags, or manual steps are needed.

**Verified project facts (main at `047a8f6`).** `Alchemy.Ruleset` declares pure `resolve(intent, snapshot, roll_context)`. `AlchemyCore.Ruleset.resolve/3` checks the intent against the boot-selected registration and normalizes the result to `%Alchemy.Ruleset.Resolution{outcome, change_requests, events}`. `roll_context` is an opaque `map()` passed through unchanged. Intents carry `action: %{id, version}`, `ruleset_id`, `ruleset_version`, `content_version`, and optional `actor`/`target`. `AlchemyCore.EventBus.dispatch/2` to `target: {:entity, id}` runs `handle_event/2` in the ready `AlchemyCore.Entity.Server`. It returns `{:ok, event, [{{:entity, id}, reply} | _]}`, or `{:error, :entity_not_found | :entity_restarting | :timeout | :nested_dispatch | ...}`. Entity IDs are UUIDv7 strings (`AlchemyCore.Entity.Id`). Core migrations in `apps/alchemy_core/priv/repo/migrations` run through `AlchemyCore.Migrator`. Components are stored as `:map` (jsonb). The test suite uses the Ecto SQL sandbox in manual mode. `EntityHelpers.setup_lifecycle!/0` opens a shared sandbox owner for entity processes. `ruleset_neutrality_test.exs` scans the core ruleset sources, including `lib/alchemy/ruleset/resolution.ex`, for Open Legend vocabulary.

**Boundaries.** T104 does not change supervision (`AlchemyCore.Application`, `EntitySupervisor`, `Entity.Branch`, `Entity.Server`), the component store (`Entity.Store`, `Alchemy.Entity.Components`), the event bus, plugin loading, or ruleset selection. The entity handler (`Alchemy.Entity.handle_event/2`, run by the #21 `Entity.Server`) stays the sole applier of change requests. T104 adds no parallel apply step and never calls `Components.put/update/delete` or `Store.save`. Core contains no Open Legend dice tables, attacks, damage, or vocabulary. Dice docs must avoid the words that `ruleset_neutrality_test.exs` forbids. Retention of audit rows, access to raw seeds, multi-entity apply, reconciliation, an outbox, and exactly-once delivery are out of scope (#18 open decision, #108, #22).

**Dice API (pure, `Alchemy.Dice`, for plugin rulesets including T107/T109).** All dice modules live under `apps/alchemy_core/lib/alchemy/dice*`. They are pure functions with no processes, no application env, and no I/O except `Rng.new/0`.

- `Alchemy.Dice.Rng` is `%Rng{algorithm: :xoshiro256ss, version: 1, seed: <<_::256>>, state: {w0, w1, w2, w3}}`. The algorithm is implemented in Elixir: xoshiro256\*\* 1.0, with the state words expanded from the seed's four 64-bit words through splitmix64, so no state can be all-zero. It does not use `:rand`, so OTP upgrades cannot change replay results. Any future algorithm change bumps `version`. API:
  - `Rng.seed(seed :: <<_::256>>) :: Rng.t()` is deterministic; a seed that is not 32 bytes raises `ArgumentError`.
  - `Rng.new() :: Rng.t()` is the production default. It is `seed(:crypto.strong_rand_bytes(32))`, the only non-pure function.
  - `Rng.uniform(rng, n) :: {1..n, Rng.t()}` uses rejection sampling, with no modulo bias.
  - `Rng.describe(rng) :: %{algorithm: atom, version: pos_integer, seed: binary}`.
- `Alchemy.Dice.roll(request, rng) :: {Alchemy.Dice.Roll.t(), Rng.t(), Alchemy.Dice.Trace.t()} | {:error, Alchemy.Dice.Error.t()}`. A successful result is the bare 3-tuple required by AC1. `request` is a plain map, or `%Alchemy.Dice.Request{}` built by `Request.new/1`. The request is kept a simple documented map so that T107/T109 can build one without core types:

  ```elixir
  %{
    groups: [%{count: pos_integer, sides: pos_integer, explode: boolean \\ false, advantage: integer \\ 0}],
    modifiers: [%{source: atom | String.t(), value: integer}] \\ [],
    target: integer | nil \\ nil,
    context: %{ruleset_version: pos_integer, action_id: String.t(), actor_id: term}
  }
  ```

  An invalid request returns `{:error, %Error{reason: :invalid_request, field: atom}}`. Generic semantics:
  - **Draw order.** Groups are rolled in order and dice in order within each group. A die's explosion chain is drawn immediately after its first face.
  - **Explosion.** With `explode: true`, a face equal to `sides` draws another face, which is added to the die's value.
  - **Advantage.** `advantage: n` with `n > 0` rolls `count + n` dice and keeps the highest `count` by die value. With `n < 0`, it rolls `count + |n|` and keeps the lowest. The ruleset-specific rules (for example, score-0 handling) belong to T109.
  - **Total.** The total is the sum of the kept dice values plus every modifier.
  - **Outcome.** `outcome` is `:success` when `total >= target`, `:failure` when it is lower, and `:none` without a target.

  `%Roll{total, outcome}`.
- **Explosion bound.** `Alchemy.Dice.max_explosions/0` returns `100`. It is the documented maximum number of explosions in one die's chain. If a die would need explosion number 101, `roll/2` returns `{:error, %Alchemy.Dice.Error{reason: :explosion_limit_exceeded, limit: 100, group: g, die: d}}`. That error carries no total, roll, or trace, and nothing is truncated or substituted. The moduledoc documents both the bound and the error. A `sides: 1, explode: true` group always exceeds the bound, whatever the seed. Tests use that group and read the limit from `max_explosions/0`.
- **Trace.** `%Alchemy.Dice.Trace{}` covers AC2:
  - `ruleset_version`, `action_id`, and `actor_id`, copied from `request.context`
  - `rng: Rng.describe(input_rng)`
  - `groups`: each group's `sides`, `count`, `advantage: %{choice: :advantage | :disadvantage | :none, extra: non_neg_integer}`, and `dice`. Each die is `%{faces: [pos_integer], value, kept: boolean}`.
  - `explosions`: `[%{group, die, face}]`, one entry per extra face drawn
  - `modifiers`
  - `running_totals`: `[%{step: term, value: integer, total: integer}]`, for each kept die and then each modifier
  - `total`, `target`, and `outcome`

  `Trace.to_map/1` returns a JSON-safe map for persistence. Determinism (AC1) covers the whole result: the roll, every trace field, and `next_state`.
- **No global `:rand`.** No dice or action module calls `:rand.*` or `Enum.random`/`Enum.shuffle`/`Enum.take_random`, and none touches the process dictionary for RNG. S10 statically scans `lib/alchemy/dice.ex`, `lib/alchemy/dice/**/*.ex`, and `lib/alchemy_core/action.ex`, `lib/alchemy_core/action/**/*.ex`, `lib/alchemy_core/action_audit.ex` for `:rand.`, `Enum.random`, `Enum.shuffle`, and `Enum.take_random`. The scan asserts first that those paths exist, so it is red in Wave 1. RNG state moves only through arguments and return values.

**Ruleset contract addition (backwards compatible).** `Alchemy.Ruleset.Resolution` gains `traces: []`: a list of `Alchemy.Dice.Trace.t()` for the rolls the ruleset made, in order. `AlchemyCore.Ruleset.normalize_resolution/2` keeps an optional `:traces` key from the plain-map form and defaults it to `[]`. The resolve signature, the intent checks, and the `roll_context` pass-through do not change. The `Alchemy.Ruleset` moduledoc documents the roll context that T104 supplies: `%{rng: Rng.t(), action_id: String.t(), actor_id: term, ruleset_id: atom, ruleset_version: pos_integer}`. A ruleset passes the RNG through successive `Alchemy.Dice.roll/2` calls. The `Resolution` moduledoc wording changes to: "the entity handler that receives the resolution is the sole applier". Existing T105 tests must stay green.

**Audit table (`action_audits`, migration `apps/alchemy_core/priv/repo/migrations/20261209120000_create_action_audits.exs`, reversible `change/0`):**

| Column | Type and constraints | Contents |
|---|---|---|
| `id` | `uuid`, primary key | |
| `idempotency_key` | `text`, not null, **unique index** | |
| `action_id` | `uuid`, not null, unique | |
| `actor_id` | `text`, not null | |
| `apply_to_id` | `text`, not null | The entity that applies the change requests. |
| `ruleset_id` | `text`, not null | |
| `ruleset_version` | `integer`, not null | |
| `content_version` | `integer`, not null | |
| `action_kind` | `text`, not null | |
| `action_kind_version` | `integer`, not null | |
| `rng_algorithm` | `text`, not null | |
| `rng_version` | `integer`, not null | |
| `seed` | `bytea`, not null | |
| `trace` | `jsonb`, not null | `%{rng, rolls: [Trace.to_map/1], outcome}`, JSON-safe |
| `outcome` | `jsonb`, not null | JSON-safe |
| `resolution` | `bytea`, not null | `:erlang.term_to_binary` of the `%Resolution{}`, for apply and later reconciliation |
| `replay_input` | `bytea`, not null | `term_to_binary(%{intent, snapshot})`, exactly as captured |
| `status` | `text`, not null, default `'unapplied'`, check `IN ('unapplied','applied')` | |
| `last_error` | `text` | |
| `applied_at` | `timestamptz` | |
| `inserted_at`, `updated_at` | `timestamptz` | |

Add a partial index on `status` where `status = 'unapplied'`. That index is for #108 reconciliation, an **unconfirmed assumption** carried from #104. Binary columns are decoded with `:erlang.binary_to_term(bin, [:safe])`. The JSON-safe encoding (`AlchemyCore.ActionAudit.json_safe/1`) is documented and deterministic:

- atoms other than `nil`, `true`, and `false` become strings
- tuples become lists
- structs become maps without `__struct__`
- map keys become strings
- non-UTF-8 binaries become lowercase hex strings, which includes the seed

**Action pipeline (`AlchemyCore.Action`, the only new runtime path).**

`perform(intent, snapshot, opts)` takes these options:
- `:idempotency_key`: a non-empty binary, required
- `:seed`: optional 32 bytes; the default is `Rng.new/0`, the secure source
- `:resolver`: a module with `resolve/3` that returns `{:ok, %Resolution{}} | {:error, term}`; the default is `AlchemyCore.Ruleset`
- `:apply_to`: the default is `intent.actor`
- `:repo`: the default is `Alchemy.Repo`
- `:dispatch_timeout`

`perform` runs these steps in this order:
1. Validate the options. `intent.actor` is required, and it is stored as `actor_id` (a string; non-binary IDs are stored with `inspect/1`).
2. If a record already exists for the key, do not resolve again; delegate to `apply/2`.
3. Generate `action_id` with `Ecto.UUID.generate/0`. Build `roll_context` from `Rng.seed(seed)`, then call `resolver.resolve(intent, snapshot, roll_context)`. On error, return `{:error, %Action.Error{reason: :resolve_failed}}` and write no row.
4. **Insert the audit row synchronously** inside `repo.transaction/1`, which is a savepoint under the sandbox, with `on_conflict: :nothing, conflict_target: :idempotency_key`. If the insert raises or returns an error, return `{:error, %Action.Error{reason: :audit_insert_failed, action_id, actor_id, detail}}` with **no dispatch**. A lost conflict race falls through to `apply/2`.
5. Call `apply/2`.

`apply(idempotency_key, opts)` runs in `repo.transaction/1`:
1. Lock the row `FOR UPDATE`. This serializes concurrent applies of the same key.
2. If the row is `applied`, return `{:ok, :already_applied, record}` and **write nothing**.
3. Otherwise decode the resolution and `EventBus.dispatch/2` an `Alchemy.Event`:
   - `type: :action_apply`, `schema_version: 1`, `source: AlchemyCore.Action`
   - `target: {:entity, apply_to_id}`
   - `payload: %{idempotency_key, action_id, actor_id, outcome, change_requests, events}`
4. If the result contains the entity's reply `:ok` or `{:ok, _}`, update the row to `status: "applied"` and set `applied_at`. Return `{:ok, record}`.
5. On any dispatch error or `{:error, _}` reply, write only `last_error` (`inspect(reason)`), keep `status: "unapplied"`, and return `{:error, %Action.Error{reason: :dispatch_failed, action_id, actor_id, detail, record}}`.

`replay(idempotency_key | record, opts)` decodes `replay_input` and calls the resolver with:
- the stored intent and snapshot, unchanged
- a roll context rebuilt from the stored `seed`, `action_id`, `actor_id`, and ruleset fields

It returns `{:ok, %{outcome: json_safe, trace: json_safe}}`, built with the same encoder as `perform`, for comparison with the stored record. `Action.Error` names `reason`, `action_id`, `actor_id`, `idempotency_key`, `detail`, and optionally `record`.

T104 adds no production caller. T109 and command work call `perform/3` from outside entity handlers. A call from inside a handler gets `:nested_dispatch`, and its record is left unapplied (see Risks).

**Rejected:**
- a process-global or `:rand`-backed RNG
- the event bus as the audit trail
- applying change requests in `AlchemyCore.Action` or the facade
- changing `Entity.Server` to add an apply call
- storing the trace only as an Erlang term (it is not auditable)
- dispatching before the insert commits
- an exactly-once outbox (#22)

## Waves

Wave 1 is Task 1 alone. It writes failing tests for all ten scenarios.

Wave 2 runs Task 2 (pure dice) and Task 3 (migration and audit schema) in parallel. Their file sets are disjoint and neither depends on the other.

Wave 3 is Task 4, the action pipeline and the small ruleset contract addition. It needs both Wave 2 tasks.

Leave Task 1's assertions intact. Implementation tasks may only fix fixture mistakes that are proven to be wrong against this plan. Run `mix test` after Wave 3.

### Task 1. Write failing tests for every approved scenario
**Role:** dev
**Tier:** pool
**Wave:** 1
**Depends on:** none
**Files:** apps/alchemy_core/test/dice_determinism_test.exs, apps/alchemy_core/test/dice_trace_test.exs, apps/alchemy_core/test/dice_explosion_bound_test.exs, apps/alchemy_core/test/dice_seed_source_test.exs, apps/alchemy_core/test/dice_rng_neutrality_test.exs, apps/alchemy_core/test/roll_audit_apply_test.exs, apps/alchemy_core/test/roll_audit_idempotency_test.exs, apps/alchemy_core/test/roll_audit_dispatch_failure_test.exs, apps/alchemy_core/test/roll_replay_test.exs, apps/alchemy_core/test/support/roll_fixtures.ex
**Covers:** S1, S2, S3, S4, S5, S6, S7, S8, S9, S10

Use exactly the QA-plan file names and test names, and pin the API and shapes in Global constraints.

**Compiling while red.** The modules do not exist yet, so the suite must still compile. Do not write struct literals or struct patterns for `Alchemy.Dice.*`, `AlchemyCore.Action*`, or `AlchemyCore.ActionAudit`. Call them through module attributes or `apply/3`, following the precedent in `test/support/entity_helpers.ex`, and match on plain maps and fields. Each test then fails because the implementation is missing, not because of a compile error.

**Dice tests (S1–S3, S9, S10)** are `async: true` and need no DB.
- **S1.** Roll a request that exercises two groups, explosions, advantage on one group, disadvantage on another, modifiers, and a target, twice from `Rng.seed(fixed_32_bytes)`. Assert that the roll, the full trace, and `next_state` are equal. Also assert that a different seed changes the next state.
- **S2.** Use a single roll that has every field at once: at least one explosion (find a fixed seed in the test that produces one, and assert the explosion is present so the fixture cannot silently degrade), an advantage choice, modifiers, and a target. Assert `ruleset_version`, `action_id`, `actor_id`, `rng.algorithm`/`version`/`seed`, the faces of every die, each explosion entry, the advantage choice and the kept/dropped flags, the modifiers, the running totals ending at `total`, `total`, and `outcome`.
- **S3.** Use `%{count: 1, sides: 1, explode: true}`. Assert `{:error, %{reason: :explosion_limit_exceeded, limit: limit}}` with `limit == Alchemy.Dice.max_explosions()`. Assert the result is a 2-tuple with no total, roll, or trace. As a control, assert that an ordinary exploding `sides: 6` roll from the same seed succeeds.
- **S9.**
  - Two `Rng.new()` calls yield different 32-byte seeds.
  - The source of `rng.ex` calls `:crypto.strong_rand_bytes`.
  - `Rng.seed(fixed)` reproduces its seed exactly.
  - `AlchemyCore.Action.perform/3` without `:seed` stores a 32-byte seed that differs between two runs, and with `seed: fixed` stores `fixed`. This part uses the audit fixtures, so it is not async.
- **S10.** Statically scan the paths listed in Global constraints, after asserting they exist, in the style of `ruleset_neutrality_test.exs`.

**Audit tests (S4–S8, `async: false`)** use `EntityHelpers.setup_lifecycle!/0` for the shared sandbox. In `roll_fixtures.ex`, define:
- a stub resolver module, whose `resolve/3` rolls once with `Alchemy.Dice.roll/2` using `roll_context.rng` and context fields, and returns a resolution map with `outcome`, a `traces` list, and one `change_requests` entry `%{op: :put, component: <fixture component>, data: %{...}}`. Build the struct via `struct(Alchemy.Ruleset.Resolution, ...)` at runtime.
- a fixture entity module, whose `handle_event/2` for `type: :action_apply` applies each change request through `Alchemy.Entity.Components`, counts applications in its state, sends `{:applied, idempotency_key}` to a test pid passed in attach data, and replies `:ok`.

Attach the entity with `EntityHelpers.attach!/4`.
- **S4.** Force a real insert fault inside the test's sandbox transaction: `ALTER TABLE action_audits ADD CONSTRAINT t104_force_fail CHECK (false) NOT VALID`. The sandbox rolls it back. Assert:
  - `{:error, %{reason: :audit_insert_failed}}`
  - no `{:applied, _}` message
  - the component is unchanged
  - zero rows for the key
- **S5.** Assert `status == "applied"`, `applied_at` is set, and the component is changed.
- **S6.** Call `apply/2`, and `perform/3` again with the same key. Assert `{:ok, :already_applied, _}`, exactly one `{:applied, key}` message, the application count is 1, and the row is unchanged field for field, including `updated_at`.
- **S7.** Detach the target entity before `perform` (`:entity_not_found`). Read the persisted row and assert `status == "unapplied"`, its `action_id` and `actor_id` match the error, and `last_error` is set.
- **S8.** Read the stored row, call `Action.replay/2`, and assert that `outcome` and `trace` equal the row's `outcome` and `trace` columns. Replay must use the row's stored `replay_input`, not a rebuilt snapshot.

Clean up attached entities with `on_exit`. Write no production code.

### Task 2. Implement the pure dice API, RNG, trace, and explosion bound
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/lib/alchemy/dice.ex, apps/alchemy_core/lib/alchemy/dice/rng.ex, apps/alchemy_core/lib/alchemy/dice/request.ex, apps/alchemy_core/lib/alchemy/dice/roll.ex, apps/alchemy_core/lib/alchemy/dice/trace.ex, apps/alchemy_core/lib/alchemy/dice/error.ex
**Covers:** S1, S2, S3, S9, S10

Implement the dice API exactly as specified in Global constraints:
- `Rng`: xoshiro256\*\* 1.0 with splitmix64 seed expansion, written with 64-bit masking (`band(x, 0xFFFF_FFFF_FFFF_FFFF)`) and bit rotation. `seed/1` and `new/0` (`:crypto.strong_rand_bytes(32)`). `uniform/2` with rejection sampling. `describe/1`.
- `Request.new/1`: validation and defaults.
- `roll/2`: the documented draw order, explosions, advantage/disadvantage keep rules, modifiers, running totals, target outcome, and the `max_explosions/0` bound of 100. The bound is checked before drawing explosion number 101. On error return `{:error, %Error{reason: :explosion_limit_exceeded, limit, group, die}}` with no partial total.
- `Trace` struct and `to_map/1`.

Moduledocs must state:
- the algorithm name and version, and that a change to either bumps `version` and invalidates replay of older records
- the request map shape, for T107/T109
- the bound and its error

Use no `:rand`, `Enum.random`/`shuffle`/`take_random`, process dictionary, or application env. Avoid the Open Legend vocabulary that `ruleset_neutrality_test.exs` forbids. Run the S1, S2, S3, and S10 test files. S9's dice half must pass; its `Action` half waits for Task 4.

### Task 3. Add the action audit migration and schema
**Role:** dev
**Tier:** pool
**Wave:** 2
**Depends on:** 1
**Files:** apps/alchemy_core/priv/repo/migrations/20261209120000_create_action_audits.exs, apps/alchemy_core/lib/alchemy_core/action_audit.ex
**Covers:** S5, S6, S7

Create the `action_audits` table, constraints, and indexes exactly as listed in Global constraints:
- a reversible `change/0`
- the status check constraint
- unique indexes on `idempotency_key` and `action_id`
- a partial index on unapplied rows

`AlchemyCore.ActionAudit` is the Ecto schema (`@primary_key {:id, :binary_id, autogenerate: true}`, `timestamps(type: :utc_datetime_usec)`) plus repo-parameterized helpers:
- `insert(repo, attrs)`, which uses `on_conflict: :nothing, conflict_target: :idempotency_key` and returns `{:ok, record} | {:ok, :conflict} | {:error, reason}`, and is wrapped in `repo.transaction/1` and rescues DB exceptions into `{:error, exception}`
- `get_by_key(repo, key)`
- `lock_by_key(repo, key)`, a `FOR UPDATE` query used inside a transaction
- `mark_applied(repo, record)`
- `record_error(repo, record, reason)`, which never changes `status`
- `json_safe/1`
- `encode_term/1` and `decode_term/1` (`[:safe]`)

Do not edit existing migrations, `Alchemy.Repo`, or test support. Confirm that `mix test` still migrates cleanly from an empty test DB, and that `mix alchemy.rollback` reverses the new version. The repeatable setup is the migration itself. The audit scenarios turn green only after Task 4.

### Task 4. Implement the audited action pipeline and roll-context contract
**Role:** dev
**Tier:** pool
**Wave:** 3
**Depends on:** 1, 2, 3
**Files:** apps/alchemy_core/lib/alchemy_core/action.ex, apps/alchemy_core/lib/alchemy_core/action/error.ex, apps/alchemy_core/lib/alchemy/ruleset/resolution.ex, apps/alchemy_core/lib/alchemy/ruleset.ex, apps/alchemy_core/lib/alchemy_core/ruleset.ex
**Covers:** S4, S5, S6, S7, S8, S9, S10

Implement `AlchemyCore.Action.perform/3`, `apply/2`, and `replay/2`, and `AlchemyCore.Action.Error`, in the order and with the semantics in Global constraints:
- the existing-key short circuit
- resolve before the insert
- a synchronous transactional insert, with no dispatch on failure
- apply under a row lock: already-applied writes nothing; the entity's `:ok`/`{:ok, _}` reply marks the row applied; any dispatch error records only `last_error` and keeps `unapplied`
- replay from the stored `replay_input`, seed, and IDs, with the same JSON-safe encoding

Dispatch only through `AlchemyCore.EventBus.dispatch/2` to `{:entity, apply_to_id}`. Never call `Components` or `Store`. The seed defaults to `Alchemy.Dice.Rng.new/0`.

In the contract modules, add `traces: []` to `Alchemy.Ruleset.Resolution`, and keep the optional `:traces` key in `AlchemyCore.Ruleset.normalize_resolution/2`. Document the roll-context keys in the `Alchemy.Ruleset` moduledoc. Update the sole-applier wording in the Resolution moduledoc. Do not change the facade's checks or signatures. Keep the neutrality scan's forbidden words out.

Run every T104 test file, `ruleset_facade_test.exs`, and `ruleset_neutrality_test.exs`, then the full `mix test`.

## Risks

- **Not exactly-once.** The entity can apply the change and `mark_applied` can then fail (for example, the DB drops after a successful dispatch). The row is then left `unapplied`, and a later `apply/2` would apply the change twice. Entity-side deduplication by `idempotency_key` in the payload is possible, but it is the entity's choice. Atomic recovery belongs to #22, and reconciliation of unapplied rows to #108. Both remain **unconfirmed assumptions**.
- **Holding a row lock across an entity call.** The lock serializes duplicate applies. It also holds a DB connection for up to the dispatch timeout (5 s by default). That is acceptable for a first slice. Callers must not call `perform/3` from inside an entity handler: `EventBus.dispatch/2` returns `:nested_dispatch`, and the row stays unapplied.
- **Single applying entity.** All change requests go to one `apply_to` entity. Change requests that span several entities (attacker and target) need either multi-entity apply or entity-to-entity events. T109 must decide; T104 does not.
- **Replay data sensitivity.** `seed` and `replay_input` (the full snapshot) are stored in clear. Retention and access remain the open #18 decision. T104 adds no policy, and later work may need to redact or expire these columns.
- **Algorithm pinning.** Replay depends on `rng_algorithm` and `rng_version`. Changing the xoshiro implementation without bumping the version would silently break replay of stored rows. S1 and S8 catch drift only within one build.
- **Trace in the contract.** The traces come from the ruleset through `Resolution.traces`. A ruleset that rolls without returning its traces produces an incomplete audit trace. T109 should assert that the traces are complete for its actions.
- **Sandbox fault injection (S4).** The `CHECK (false) NOT VALID` constraint is DDL inside the sandbox transaction. The insert must run in `repo.transaction/1`, which becomes a savepoint, so that the aborted statement does not poison the test's transaction before its assertions run.
