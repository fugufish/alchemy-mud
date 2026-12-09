defmodule AlchemyCore.DiceTraceTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.RollFixtures, as: F

  test "completed roll trace carries ruleset version, actor, seed, dice, explosions, modifiers, totals, and outcome" do
    {roll, _, trace} = F.dice_roll(F.kat3_request(), F.rng_seed(F.kat2_seed()))
    assert %{total: 21, outcome: :success} = roll
    assert F.plain(trace) == F.kat3_trace()

    disadvantage_request =
      put_in(F.kat3_request(), [:groups], [%{count: 1, sides: 6, advantage: -2}])

    {_, _, disadvantage} = F.dice_roll(disadvantage_request, F.rng_seed(F.kat2_seed()))

    assert [%{advantage: %{choice: :disadvantage, extra: 2}, dice: dice}] =
             disadvantage.groups

    assert length(dice) == 3
    assert Enum.count(dice, & &1.kept) == 1

    {_lowest, lowest_index} =
      dice |> Enum.with_index() |> Enum.min_by(fn {die, index} -> {die.value, index} end)

    assert Enum.at(dice, lowest_index).kept

    request = F.kat3_request()

    invalid = [
      {:sides, put_in(request, [:groups, Access.at(0), :sides], 1_000_001)},
      {:count, put_in(request, [:groups, Access.at(0), :count], 0)},
      {:advantage, put_in(request, [:groups, Access.at(0), :advantage], 101)},
      {:groups, %{request | groups: []}},
      {:modifiers, %{request | modifiers: List.duplicate(%{source: :x, value: 1}, 33)}},
      {:target, %{request | target: 1_000_000_001}}
    ]

    for {field, bad_request} <- invalid do
      assert {:error, %{reason: :invalid_request, field: ^field}} =
               F.dice_roll(bad_request, F.rng_seed(F.fixed_seed()))
    end
  end
end
