defmodule Alchemy.Ruleset.Resolution do
  @moduledoc """
  Typed success value of a ruleset resolution.

  `outcome` is the ruleset's result term. `change_requests` are component
  changes the ruleset asks for; `events` are events it asks to emit. Both are
  requests only. The entity handler that receives the resolution is the sole
  applier. `traces` lists the ruleset's dice traces in roll order.
  """

  @enforce_keys [:outcome]
  defstruct outcome: nil, change_requests: [], events: [], traces: []

  @type t :: %__MODULE__{
          outcome: term(),
          change_requests: [map()],
          events: [map()],
          traces: [Alchemy.Dice.Trace.t()]
        }
end
