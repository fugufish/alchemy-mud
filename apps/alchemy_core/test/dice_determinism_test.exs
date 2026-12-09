defmodule AlchemyCore.DiceDeterminismTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.RollFixtures, as: F

  test "same seed, algorithm version, and roll request reproduce the same roll, trace, and next state" do
    assert F.rng_current() == %{algorithm: :xoshiro256ss, version: 1}

    {draws1, _} = F.take_next(F.rng_seed(F.kat1_seed()), 4)
    assert draws1 == F.kat1_draws()

    {draws2, rng2} = F.take_next(F.rng_seed(F.kat2_seed()), 4)
    assert draws2 == F.kat2_draws()
    assert rng2.state == F.kat2_state()

    {roll, next_rng, trace} = F.dice_roll(F.kat3_request(), F.rng_seed(F.kat2_seed()))
    assert %{total: 21, outcome: :success} = roll
    assert F.plain(trace) == F.kat3_trace()
    assert next_rng.state == F.kat3_next_state()

    request = %{
      F.kat3_request()
      | groups: [
          %{count: 2, sides: 6, explode: true, advantage: 1},
          %{count: 2, sides: 20, explode: true, advantage: -1}
        ]
    }

    first = F.dice_roll(request, F.rng_seed(F.fixed_seed()))
    second = F.dice_roll(request, F.rng_seed(F.fixed_seed()))
    assert first == second
    {_, first_next, first_trace} = first

    assert first_trace.groups |> Enum.map(& &1.advantage.choice) ==
             [:advantage, :disadvantage]

    alternate_seed = <<2::little-64, 2::little-64, 3::little-64, 4::little-64>>
    {_, alternate_next, _} = F.dice_roll(request, F.rng_seed(alternate_seed))
    refute first_next.state == alternate_next.state
  end
end
