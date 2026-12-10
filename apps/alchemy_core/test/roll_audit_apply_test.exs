defmodule AlchemyCore.RollAuditInsertFailureTest do
  use ExUnit.Case, async: false
  alias AlchemyCore.{EntityHelpers, RollFixtures}

  setup do
    EntityHelpers.setup_lifecycle!()
    :ok
  end

  test "entity does not apply outcome when the audit insert fails" do
    assert Code.ensure_loaded?(AlchemyCore.Action)
    assert function_exported?(AlchemyCore.Action, :perform, 3)
    id = RollFixtures.attach_entity!()
    key = RollFixtures.idempotency_key()
    before_state = RollFixtures.entity_view(id)
    RollFixtures.force_insert_fault!()

    assert {:error, %{reason: :audit_insert_failed, action_id: action_id, actor_id: ^id}} =
             RollFixtures.perform(
               RollFixtures.intent(id),
               RollFixtures.snapshot(:insert_fault),
               key,
               seed: RollFixtures.fixed_seed()
             )

    assert is_binary(action_id)
    refute_receive {:applied, ^key}
    assert RollFixtures.entity_view(id) == before_state
    assert RollFixtures.count_audits(key) == 0
  end
end

defmodule AlchemyCore.RollAuditApplyTest do
  use ExUnit.Case, async: false
  alias AlchemyCore.{EntityHelpers, RollFixtures}

  setup do
    EntityHelpers.setup_lifecycle!()
    :ok
  end

  test "audit record status becomes applied once the entity applies the outcome" do
    id = RollFixtures.attach_entity!()
    key = RollFixtures.idempotency_key()

    assert {:ok, _record} =
             RollFixtures.perform(RollFixtures.intent(id), RollFixtures.snapshot(:success), key,
               seed: RollFixtures.fixed_seed()
             )

    assert_receive {:applied, ^key}
    row = RollFixtures.fetch_audit!(key)
    assert row.status == "applied"
    assert row.dispatch_attempts == 1
    assert row.applied_at != nil

    assert RollFixtures.entity_view(id).components[:health] ==
             %{hp: RollFixtures.applied_hp()}

    assert RollFixtures.entity_view(id).applications == 1
  end

  test "malformed intents fail before resolve, audit, or dispatch" do
    intent = RollFixtures.intent("actor-id")

    for {invalid, field} <- [
          {Map.delete(intent, :ruleset_id), :ruleset_id},
          {Map.delete(intent, :ruleset_version), :ruleset_version},
          {Map.delete(intent, :content_version), :content_version},
          {Map.delete(intent, :action), :action},
          {put_in(intent.action, %{version: 1}), :action},
          {put_in(intent.action, %{id: :strike}), :action}
        ] do
      key = RollFixtures.idempotency_key()

      assert {:error, %{reason: :invalid_options, detail: {:intent, ^field}}} =
               RollFixtures.perform(invalid, RollFixtures.snapshot(:invalid_intent), key,
                 seed: RollFixtures.fixed_seed()
               )

      refute_receive {:roll_fixture_resolve, _, _, _}
      refute_receive {:applied, ^key}
      assert RollFixtures.count_audits(key) == 0
    end
  end
end
