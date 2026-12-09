defmodule Alchemy.Dice do
  @moduledoc """
  Pure, replayable dice for rulesets.

  `roll/2` takes a request (a plain map or `Alchemy.Dice.Request`; see that
  module for the shape and input limits) and an explicit
  `Alchemy.Dice.Rng`, and returns `{roll, next_rng, trace}`. The same seed,
  RNG version, and request always give the same roll, trace, and next
  generator. Thread `next_rng` into the following roll. Nothing here uses a
  process, application env, or I/O.

  ## Semantics

  All indexes are 0-based.

    * **Draw order.** Groups are rolled in list order. Within a group,
      `count + abs(advantage)` dice are rolled in index order. Each die's first
      face is drawn, then its whole explosion chain, before the next die.
    * **Explosion.** With `explode: true`, a face equal to `sides` draws
      another face, appended to the die's `faces`. A die's `value` is the sum
      of its faces.
    * **Advantage.** `advantage > 0` keeps the `count` dice with the highest
      value; `advantage < 0` keeps the `count` dice with the lowest value.
      **Ties go to the lower index**: dice are ranked by `{-value, index}` for
      advantage and by `{value, index}` for disadvantage. `kept` flags are
      reported in roll order.
    * **Total and outcome.** The total is the sum of the kept die values plus
      every modifier. `outcome` is `:success` when `total >= target`,
      `:failure` when lower, and `:none` without a target.

  ## Explosion bound

  One die's chain may explode at most `max_explosions/0` (100) times. If a die
  has already exploded that many times and its last face still equals
  `sides`, `roll/2` returns `{:error, %Alchemy.Dice.Error{reason:
  :explosion_limit_exceeded, limit: 100, group: g, die: d}}`. The roll is
  abandoned: no total, roll, or trace is returned, and nothing is truncated or
  substituted. A `sides: 1, explode: true` group always exceeds the bound.
  """

  alias Alchemy.Dice.{Error, Request, Rng, Roll, Trace}

  @max_explosions 100

  @doc "The maximum number of explosions in one die's chain."
  @spec max_explosions() :: pos_integer()
  def max_explosions, do: @max_explosions

  @doc "Rolls `request` with `rng`. See the module doc for the semantics."
  @spec roll(map() | Request.t(), Rng.t()) ::
          {Roll.t(), Rng.t(), Trace.t()} | {:error, Error.t()}
  def roll(request, %Rng{} = rng) do
    with {:ok, request} <- Request.new(request),
         {:ok, groups, explosions, next_rng} <- roll_groups(request.groups, rng) do
      build(request, groups, explosions, rng, next_rng)
    end
  end

  defp roll_groups(groups, rng) do
    groups
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, [], [], rng}, fn {group, g}, {:ok, rolled, explosions, rng} ->
      case roll_group(group, g, rng) do
        {:ok, group_trace, group_explosions, rng} ->
          {:cont, {:ok, [group_trace | rolled], [group_explosions | explosions], rng}}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
    |> case do
      {:ok, rolled, explosions, rng} ->
        {:ok, Enum.reverse(rolled), explosions |> Enum.reverse() |> List.flatten(), rng}

      error ->
        error
    end
  end

  defp roll_group(group, g, rng) do
    extra = abs(group.advantage)

    0..(group.count + extra - 1)
    |> Enum.reduce_while({:ok, [], [], rng}, fn d, {:ok, dice, explosions, rng} ->
      case roll_die(group, g, d, rng) do
        {:ok, faces, rng} ->
          die_explosions = for face <- tl(faces), do: %{group: g, die: d, face: face}
          {:cont, {:ok, [faces | dice], [die_explosions | explosions], rng}}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
    |> case do
      {:ok, dice, explosions, rng} ->
        faces = Enum.reverse(dice)

        group_trace = %{
          sides: group.sides,
          count: group.count,
          advantage: %{choice: choice(group.advantage), extra: extra},
          dice: keep(faces, group.count, group.advantage)
        }

        {:ok, group_trace, explosions |> Enum.reverse() |> List.flatten(), rng}

      error ->
        error
    end
  end

  defp roll_die(group, g, d, rng) do
    {face, rng} = Rng.uniform(rng, group.sides)
    chain(group, g, d, [face], 0, rng)
  end

  defp chain(%{explode: true, sides: sides} = group, g, d, [sides | _] = faces, exploded, rng) do
    if exploded >= @max_explosions do
      {:error,
       %Error{reason: :explosion_limit_exceeded, limit: @max_explosions, group: g, die: d}}
    else
      {face, rng} = Rng.uniform(rng, sides)
      chain(group, g, d, [face | faces], exploded + 1, rng)
    end
  end

  defp chain(_group, _g, _d, faces, _exploded, rng), do: {:ok, Enum.reverse(faces), rng}

  defp choice(advantage) when advantage > 0, do: :advantage
  defp choice(advantage) when advantage < 0, do: :disadvantage
  defp choice(_advantage), do: :none

  defp keep(faces, count, advantage) do
    dice = faces |> Enum.map(&%{faces: &1, value: Enum.sum(&1)}) |> Enum.with_index()

    kept =
      case advantage do
        0 ->
          MapSet.new(0..(count - 1))

        advantage ->
          rank =
            if advantage > 0,
              do: fn {die, index} -> {-die.value, index} end,
              else: fn {die, index} -> {die.value, index} end

          dice |> Enum.sort_by(rank) |> Enum.take(count) |> MapSet.new(&elem(&1, 1))
      end

    Enum.map(dice, fn {die, index} -> Map.put(die, :kept, MapSet.member?(kept, index)) end)
  end

  defp build(request, groups, explosions, rng, next_rng) do
    die_steps =
      for {group, g} <- Enum.with_index(groups),
          {die, d} <- Enum.with_index(group.dice),
          die.kept,
          do: {{:die, g, d}, die.value}

    modifier_steps =
      for {modifier, i} <- Enum.with_index(request.modifiers),
          do: {{:modifier, i}, modifier.value}

    {running_totals, total} =
      Enum.map_reduce(die_steps ++ modifier_steps, 0, fn {step, value}, total ->
        total = total + value
        {%{step: step, value: value, total: total}, total}
      end)

    outcome = outcome(total, request.target)
    context = request.context

    trace = %Trace{
      ruleset_version: context.ruleset_version,
      action_id: context.action_id,
      actor_id: context.actor_id,
      rng: Rng.describe(rng),
      groups: groups,
      explosions: explosions,
      modifiers: request.modifiers,
      running_totals: running_totals,
      total: total,
      target: request.target,
      outcome: outcome
    }

    {%Roll{total: total, outcome: outcome}, next_rng, trace}
  end

  defp outcome(_total, nil), do: :none
  defp outcome(total, target) when total >= target, do: :success
  defp outcome(_total, _target), do: :failure
end
