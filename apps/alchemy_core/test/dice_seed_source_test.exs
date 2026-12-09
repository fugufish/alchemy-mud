defmodule AlchemyCore.DiceSeedSourceTest do
  use ExUnit.Case, async: false
  alias AlchemyCore.{EntityHelpers, RollFixtures}

  setup do
    EntityHelpers.setup_lifecycle!()
    :ok
  end

  test "production seeding uses a secure source while tests inject a fixed seed" do
    first = RollFixtures.rng_new()
    second = RollFixtures.rng_new()
    assert byte_size(first.seed) == 32
    assert byte_size(second.seed) == 32
    refute first.seed == <<0::256>>
    refute second.seed == <<0::256>>
    refute first.seed == second.seed

    assert File.read!(Path.expand("../lib/alchemy/dice/rng.ex", __DIR__)) =~
             ":crypto.strong_rand_bytes"

    fixed = RollFixtures.fixed_seed()
    assert RollFixtures.rng_seed(fixed).seed == fixed

    for invalid <- [<<0::256>>, <<1, 2, 3>>] do
      assert_raise ArgumentError, fn -> RollFixtures.rng_seed(invalid) end
    end

    id = RollFixtures.attach_entity!()
    intent = RollFixtures.intent(id)

    for invalid <- [<<0::256>>, <<1, 2, 3>>, :not_a_binary] do
      key = RollFixtures.idempotency_key()

      assert {:error, %{reason: :invalid_options}} =
               RollFixtures.perform(intent, RollFixtures.snapshot(:invalid), key, seed: invalid)

      refute_receive {:roll_fixture_resolve, _, _, _}
      refute_receive {:applied, ^key}
      assert RollFixtures.count_audits(key) == 0
    end

    generated =
      for marker <- [:first, :second] do
        key = RollFixtures.idempotency_key()
        assert {:ok, _} = RollFixtures.perform(intent, RollFixtures.snapshot(marker), key)
        assert_receive {:roll_fixture_resolve, RollFixtures.StubResolver, _, _}
        assert_receive {:applied, ^key}
        RollFixtures.fetch_audit!(key).seed
      end

    assert Enum.all?(generated, &(byte_size(&1) == 32))
    assert Enum.uniq(generated) == generated

    key = RollFixtures.idempotency_key()

    assert {:ok, _} =
             RollFixtures.perform(intent, RollFixtures.snapshot(:fixed), key, seed: fixed)

    assert RollFixtures.fetch_audit!(key).seed == fixed
  end
end
