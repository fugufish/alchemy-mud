defmodule Alchemy.Dice.Error do
  @moduledoc """
  Failure returned by `Alchemy.Dice.roll/2`. An error never carries a total,
  a roll, or a trace.

    * `:invalid_request` - the request broke an input limit. `field` names
      the limit (see `Alchemy.Dice.Request`) and `detail` holds the
      offending value. Nothing was drawn.
    * `:explosion_limit_exceeded` - die `die` of group `group` had already
      exploded `limit` times (`Alchemy.Dice.max_explosions/0`) and its last
      face was still its highest. The roll is abandoned, not truncated.
  """

  defexception [:reason, :field, :detail, :limit, :group, :die]

  @type t :: %__MODULE__{
          reason: :invalid_request | :explosion_limit_exceeded,
          field: atom() | nil,
          detail: term(),
          limit: pos_integer() | nil,
          group: non_neg_integer() | nil,
          die: non_neg_integer() | nil
        }

  @impl true
  def message(%__MODULE__{reason: :invalid_request, field: field, detail: detail}),
    do: "invalid dice request field #{inspect(field)}: #{inspect(detail)}"

  def message(%__MODULE__{reason: :explosion_limit_exceeded} = error),
    do: "die #{error.die} of group #{error.group} exceeded the explosion limit of #{error.limit}"
end
