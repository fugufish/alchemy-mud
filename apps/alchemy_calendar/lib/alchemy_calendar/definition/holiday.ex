defmodule AlchemyCalendar.Definition.Holiday do
  @moduledoc "A named holiday on a fixed month and day."

  defstruct [:name, :month, :day]

  @type t :: %__MODULE__{name: String.t(), month: integer(), day: integer()}
end
