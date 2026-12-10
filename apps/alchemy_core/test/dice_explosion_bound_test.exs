defmodule AlchemyCore.DiceExplosionBoundTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.RollFixtures, as: F
  @dice Alchemy.Dice

  test "explosion chain beyond the documented bound returns the documented error without altering the total" do
    limit = apply(@dice, :max_explosions, [])
    assert limit == 100
    request = %{F.kat3_request() | groups: [%{count: 1, sides: 1, explode: true}]}
    result = F.dice_roll(request, F.rng_seed(F.fixed_seed()))

    assert {:error, %{reason: :explosion_limit_exceeded, limit: ^limit, group: 0, die: 0} = error} =
             result

    assert tuple_size(result) == 2
    refute Map.has_key?(error, :total)
    refute Map.has_key?(error, :roll)
    refute Map.has_key?(error, :trace)

    ordinary = %{F.kat3_request() | groups: [%{count: 1, sides: 6, explode: true}]}
    assert {roll, _rng, trace} = F.dice_roll(ordinary, F.rng_seed(F.fixed_seed()))
    assert is_integer(roll.total)
    assert trace.total == roll.total
  end
end
