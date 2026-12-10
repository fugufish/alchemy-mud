defmodule AlchemyCore.RollReplayTest do
  use ExUnit.Case, async: false
  alias AlchemyCore.{EntityHelpers, RollFixtures}

  setup do
    EntityHelpers.setup_lifecycle!()
    :ok
  end

  test "replay from captured snapshot, seed, and intent matches the stored audit record's outcome and trace" do
    id = RollFixtures.attach_entity!()
    key = RollFixtures.idempotency_key()
    intent = RollFixtures.intent(id)
    snapshot = RollFixtures.snapshot({:original, System.unique_integer([:positive])})
    assert {:ok, _} = RollFixtures.perform(intent, snapshot, key, seed: RollFixtures.fixed_seed())
    assert_receive {:roll_fixture_resolve, RollFixtures.StubResolver, ^intent, ^snapshot}
    row = RollFixtures.fetch_audit!(key)

    assert %{intent: ^intent, snapshot: ^snapshot} =
             RollFixtures.decode_replay_input(row.replay_input)

    assert {:ok, %{outcome: outcome, trace: trace}} = RollFixtures.replay(key)
    assert outcome == row.outcome
    assert trace == row.trace
    assert_receive {:roll_fixture_resolve, RollFixtures.StubResolver, ^intent, ^snapshot}

    assert {:error, %{reason: :ruleset_version_unavailable}} =
             RollFixtures.replay(key, resolver: RollFixtures.MismatchedResolver)

    refute_receive {:roll_fixture_resolve, RollFixtures.MismatchedResolver, _, _}

    for changes <- [[rng_version: 2], [rng_version: 1, rng_algorithm: "other"]] do
      assert 1 == RollFixtures.update_audit!(key, changes)
      assert {:error, %{reason: :rng_version_unavailable}} = RollFixtures.replay(key)
      refute_receive {:roll_fixture_resolve, RollFixtures.StubResolver, _, _}
    end
  end
end
