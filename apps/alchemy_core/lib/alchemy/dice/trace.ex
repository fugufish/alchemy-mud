defmodule Alchemy.Dice.Trace do
  @moduledoc """
  Complete record of one `Alchemy.Dice.roll/2`, enough to audit and replay it.

    * `ruleset_version`, `action_id`, `actor_id` - copied from the request
      `context`.
    * `rng` - `Alchemy.Dice.Rng.describe/1` of the generator the roll started
      from: its algorithm, version, and seed.
    * `groups` - one entry per request group, in order:
      `%{sides, count, advantage: %{choice, extra}, dice}`. `choice` is
      `:advantage`, `:disadvantage`, or `:none`; `extra` is the number of
      additional dice rolled for it. `dice` lists every rolled die in roll
      order as `%{faces, value, kept}`.
    * `explosions` - `%{group, die, face}` for every extra face, in roll order.
    * `modifiers` - the request modifiers, `%{source, value}`.
    * `running_totals` - `%{step, value, total}` for each kept die in roll
      order (`step: {:die, group, die}`), then each modifier
      (`step: {:modifier, index}`). All indexes are 0-based.
    * `total`, `target`, `outcome` - as in `Alchemy.Dice.Roll`.

  `to_map/1` gives a JSON-safe form for persistence.
  """

  alias Alchemy.JsonSafe

  @enforce_keys [
    :ruleset_version,
    :action_id,
    :actor_id,
    :rng,
    :groups,
    :explosions,
    :modifiers,
    :running_totals,
    :total,
    :target,
    :outcome
  ]
  defstruct @enforce_keys

  @type step :: {:die, non_neg_integer(), non_neg_integer()} | {:modifier, non_neg_integer()}
  @type t :: %__MODULE__{
          ruleset_version: pos_integer(),
          action_id: String.t(),
          actor_id: term(),
          rng: %{algorithm: atom(), version: pos_integer(), seed: binary()},
          groups: [
            %{
              sides: pos_integer(),
              count: pos_integer(),
              advantage: %{
                choice: :advantage | :disadvantage | :none,
                extra: non_neg_integer()
              },
              dice: [%{faces: [pos_integer()], value: pos_integer(), kept: boolean()}]
            }
          ],
          explosions: [
            %{group: non_neg_integer(), die: non_neg_integer(), face: pos_integer()}
          ],
          modifiers: [%{source: atom() | String.t(), value: integer()}],
          running_totals: [%{step: step(), value: integer(), total: integer()}],
          total: integer(),
          target: integer() | nil,
          outcome: :success | :failure | :none
        }

  @doc """
  Returns a JSON-safe map of the trace.

  Keys are strings, atoms other than `nil`, `true`, and `false` become
  strings, tuples become lists, the seed becomes lowercase hex, and any other
  non-UTF-8 binary becomes lowercase hex. Any other term that has no JSON
  form, such as a pid, reference, function, or bitstring, becomes its
  `inspect/1` string.
  """
  @spec to_map(t()) :: map()
  def to_map(%__MODULE__{} = trace) do
    rng = %{trace.rng | seed: Base.encode16(trace.rng.seed, case: :lower)}

    trace
    |> Map.from_struct()
    |> Map.put(:rng, rng)
    |> JsonSafe.encode()
  end
end
