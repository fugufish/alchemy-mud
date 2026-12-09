defmodule Alchemy.Ruleset.Resolution do
  @moduledoc """
  Typed success value of a ruleset resolution.

  `outcome` is the ruleset's result term. `change_requests` are component
  changes the ruleset asks for; `events` are events it asks to emit. Both are
  requests only. Neither the ruleset nor `AlchemyCore.Ruleset` applies them:
  the entity handler that called the facade is the sole applier.
  """

  @enforce_keys [:outcome]
  defstruct outcome: nil, change_requests: [], events: []

  @type t :: %__MODULE__{
          outcome: term(),
          change_requests: [map()],
          events: [map()]
        }
end
