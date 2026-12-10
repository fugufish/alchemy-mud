defmodule AlchemyCore.RollAuditIdempotencyTest do
  use ExUnit.Case, async: false
  alias AlchemyCore.{EntityHelpers, RollFixtures}

  setup do
    EntityHelpers.setup_lifecycle!()
    :ok
  end

  test "second apply with the same idempotency key does not reapply the outcome" do
    id = RollFixtures.attach_entity!()
    key = RollFixtures.idempotency_key()
    intent = RollFixtures.intent(id)
    snapshot = RollFixtures.snapshot(:once)
    assert {:ok, _} = RollFixtures.perform(intent, snapshot, key, seed: RollFixtures.fixed_seed())
    assert_receive {:applied, ^key}
    assert_receive {:roll_fixture_resolve, RollFixtures.StubResolver, ^intent, ^snapshot}
    original = RollFixtures.fetch_audit!(key)
    assert original.status == "applied"

    assert {:ok, :already_applied, _} = RollFixtures.apply_action(key)

    assert {:ok, :already_applied, _} =
             RollFixtures.perform(intent, snapshot, key, seed: RollFixtures.fixed_seed())

    refute_receive {:applied, ^key}
    assert RollFixtures.entity_view(id).applications == 1
    assert RollFixtures.fetch_audit!(key) == original
    assert RollFixtures.count_audits(key) == 1
    refute_receive {:roll_fixture_resolve, _, _, _}
  end
end
