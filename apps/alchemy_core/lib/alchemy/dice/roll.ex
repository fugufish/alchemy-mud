defmodule Alchemy.Dice.Roll do
  @moduledoc """
  Result of a successful `Alchemy.Dice.roll/2`.

  `total` is the sum of the kept die values plus every modifier. `outcome` is
  `:success` when `total >= target`, `:failure` when it is lower, and `:none`
  when the request had no target.
  """

  @enforce_keys [:total, :outcome]
  defstruct [:total, :outcome]

  @type t :: %__MODULE__{total: integer(), outcome: :success | :failure | :none}
end
