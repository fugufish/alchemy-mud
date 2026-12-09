defmodule AlchemyCalendar.WorldClock.View do
  @moduledoc """
  A world's game time as returned by the clock API.

  `instant` is game minutes since day one of the world's epoch. `moment` is
  T46's conversion of that instant with only its `year` shifted by
  `epoch_year - 1`; weekday, season and phase are unchanged. `rate` is
  `{numerator, denominator}` game minutes per real second.
  """

  alias AlchemyCalendar.Conversion
  alias AlchemyCalendar.Definition
  alias AlchemyCalendar.Moment
  alias AlchemyCalendar.WorldClock.Calculation
  alias AlchemyCalendar.WorldClock.State

  @enforce_keys [:instant, :moment, :revision, :rate, :paused]
  defstruct [:instant, :moment, :revision, :rate, :paused]

  @type t :: %__MODULE__{
          instant: non_neg_integer(),
          moment: Moment.t(),
          revision: pos_integer(),
          rate: {pos_integer(), pos_integer()},
          paused: boolean()
        }

  @doc """
  Builds a view from one clock state snapshot, `elapsed_ms` of running time
  since that snapshot, and the definition of the state's revision.
  """
  @spec build(State.t(), Definition.t(), non_neg_integer()) ::
          {:ok, t()} | {:error, :revision_mismatch | :negative_instant | :invalid_instant}
  def build(state, %Definition{} = definition, elapsed_ms \\ 0) do
    if definition.world_id == state.world_id and definition.revision == state.revision do
      instant = Calculation.current_instant(state, elapsed_ms)

      with {:ok, moment} <- Conversion.convert(definition, instant) do
        {:ok,
         %__MODULE__{
           instant: instant,
           moment: %{moment | year: moment.year + state.epoch_year - 1},
           revision: state.revision,
           rate: {state.rate_numerator, state.rate_denominator},
           paused: state.paused
         }}
      end
    else
      {:error, :revision_mismatch}
    end
  end
end
