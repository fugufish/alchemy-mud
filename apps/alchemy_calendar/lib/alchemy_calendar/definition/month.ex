defmodule AlchemyCalendar.Definition.Month do
  @moduledoc "A named month and its length in days."

  defstruct [:name, :days]

  @type t :: %__MODULE__{name: String.t(), days: integer()}
end
