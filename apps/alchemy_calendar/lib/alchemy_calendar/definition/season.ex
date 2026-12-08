defmodule AlchemyCalendar.Definition.Season do
  @moduledoc "A named day-of-year range, inclusive at both ends."

  defstruct [:name, :start_day, :end_day]

  @type t :: %__MODULE__{name: String.t(), start_day: integer(), end_day: integer()}
end
