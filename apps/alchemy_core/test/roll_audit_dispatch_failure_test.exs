defmodule AlchemyCore.RollAuditDispatchFailureTest do
  use ExUnit.Case, async: false
  alias AlchemyCore.{EntityHelpers, RollFixtures}

  setup do
    EntityHelpers.setup_lifecycle!()
    :ok
  end

  test "audit record stays unapplied and names action id and actor id when entity dispatch fails" do
    id = RollFixtures.attach_entity!()
    assert :ok = AlchemyCore.EntitySupervisor.detach(id)
    key = RollFixtures.idempotency_key()

    assert {:error, %{reason: :dispatch_failed, action_id: action_id, actor_id: ^id}} =
             RollFixtures.perform(
               RollFixtures.intent(id),
               RollFixtures.snapshot(:missing_entity),
               key,
               seed: RollFixtures.fixed_seed()
             )

    row = RollFixtures.fetch_audit!(key)
    assert row.status == "unapplied"
    assert row.dispatch_attempts == 1
    assert row.last_error != nil
    assert row.action_id == action_id
    assert row.actor_id == id
    refute_receive {:applied, ^key}
  end

  test "ambiguous dispatch is not retried after the entity callback ran" do
    id = RollFixtures.attach_entity!()
    subscription_id = {:t104_sync_failure, make_ref()}

    assert {:ok, ^subscription_id} =
             AlchemyCore.EventBus.subscribe(%{
               id: subscription_id,
               filter: %{type: :action_apply, target: {:entity, id}},
               mode: :sync,
               handler: fn _event -> {:error, :forced_subscriber_failure} end
             })

    on_exit(fn -> AlchemyCore.EventBus.unsubscribe(subscription_id) end)

    key = RollFixtures.idempotency_key()

    assert {:error, %{reason: :dispatch_failed}} =
             RollFixtures.perform(RollFixtures.intent(id), RollFixtures.snapshot(:ambiguous), key,
               seed: RollFixtures.fixed_seed()
             )

    assert_receive {:applied, ^key}
    assert RollFixtures.entity_view(id).applications == 1
    original = RollFixtures.fetch_audit!(key)
    assert original.status == "unapplied"
    assert original.dispatch_attempts == 1
    assert original.last_error != nil

    assert {:error, %{reason: :needs_reconciliation}} = RollFixtures.apply_action(key)
    refute_receive {:applied, ^key}
    assert RollFixtures.entity_view(id).applications == 1
    assert RollFixtures.fetch_audit!(key) == original
  end
end
