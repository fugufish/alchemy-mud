defmodule AlchemyCalendar.WorldClock.Calculation do
  @moduledoc """
  Pure world-clock arithmetic.

  A clock checkpoint is `instant_minutes` plus the reduced fraction
  `remainder_numerator / remainder_denominator`. Elapsed real time at rate
  `rate_numerator / rate_denominator` game minutes per real second adds the
  exact rational `elapsed_ms * rate_numerator / (rate_denominator * 1000)`.
  No float is used, so repeated folds and rate changes lose no sub-minute
  time. Callers pass elapsed milliseconds and UTC values in; nothing here
  reads a clock.
  """

  alias AlchemyCalendar.WorldClock.State

  @max_bigint 9_223_372_036_854_775_807

  @type remainder :: {non_neg_integer(), pos_integer()}
  @type rate :: {pos_integer(), pos_integer()}
  @type utc_report :: %{
          direction: :forward | :backward,
          delta_ms: integer(),
          delta_seconds: integer(),
          threshold_seconds: pos_integer()
        }

  @doc """
  Adds `elapsed_ms` at `rate` to `instant` and its carried `remainder`.

  Returns the new instant and reduced remainder, or `{:error, :overflow}`
  when the instant or remainder denominator would exceed a Postgres bigint.
  """
  @spec advance(non_neg_integer(), remainder(), non_neg_integer(), rate()) ::
          {:ok, {non_neg_integer(), remainder()}} | {:error, :overflow}
  def advance(instant, {rn, rd}, elapsed_ms, {num, den})
      when is_integer(instant) and instant >= 0 and is_integer(rn) and rn >= 0 and
             is_integer(rd) and rd > 0 and is_integer(elapsed_ms) and elapsed_ms >= 0 and
             is_integer(num) and num > 0 and is_integer(den) and den > 0 do
    added_den = den * 1000
    numerator = rn * added_den + elapsed_ms * num * rd
    denominator = rd * added_den
    whole = div(numerator, denominator)
    fraction = rem(numerator, denominator)
    gcd = Integer.gcd(fraction, denominator)
    result = {instant + whole, {div(fraction, gcd), div(denominator, gcd)}}

    case result do
      {next, {_, next_den}} when next > @max_bigint or next_den > @max_bigint ->
        {:error, :overflow}

      ok ->
        {:ok, ok}
    end
  end

  @doc """
  Folds `elapsed_ms` into a clock state at its current rate.

  A paused state folds zero and is returned unchanged.
  """
  @spec fold(State.t(), non_neg_integer()) :: {:ok, State.t()} | {:error, :overflow}
  def fold(%{paused: true} = state, elapsed_ms) when is_integer(elapsed_ms) and elapsed_ms >= 0,
    do: {:ok, state}

  def fold(state, elapsed_ms) do
    with {:ok, {instant, {rn, rd}}} <-
           advance(state.instant_minutes, remainder(state), elapsed_ms, rate(state)) do
      {:ok,
       %{state | instant_minutes: instant, remainder_numerator: rn, remainder_denominator: rd}}
    end
  end

  @doc """
  The game instant a running read reports `elapsed_ms` after the checkpoint:
  the checkpoint instant plus the floor of the carried fraction and the
  current elapsed increment. A paused state reports its checkpoint instant.
  """
  @spec current_instant(State.t(), non_neg_integer()) :: non_neg_integer()
  def current_instant(%{paused: true} = state, _elapsed_ms), do: state.instant_minutes

  def current_instant(state, elapsed_ms) when is_integer(elapsed_ms) and elapsed_ms >= 0 do
    {rn, rd} = remainder(state)
    {num, den} = rate(state)
    added_den = den * 1000
    state.instant_minutes + div(rn * added_den + elapsed_ms * num * rd, rd * added_den)
  end

  @doc """
  Classifies the UTC interval from `anchor_utc` to `observed_utc` for an
  offline restore.

  Returns the elapsed milliseconds to fold, which is always `0` because game
  time does not advance while offline, and an anomaly report or `nil`. A
  backward interval reports `:backward`. A forward interval strictly above
  `threshold_seconds` reports `:forward`; exactly the threshold is not
  reported. `delta_seconds` truncates toward zero.
  """
  @spec offline_elapsed(DateTime.t(), DateTime.t(), pos_integer()) ::
          {0, utc_report() | nil}
  def offline_elapsed(%DateTime{} = anchor_utc, %DateTime{} = observed_utc, threshold_seconds)
      when is_integer(threshold_seconds) and threshold_seconds > 0 do
    delta_ms = DateTime.diff(observed_utc, anchor_utc, :millisecond)

    cond do
      delta_ms < 0 ->
        {0, report(:backward, delta_ms, threshold_seconds)}

      delta_ms > threshold_seconds * 1000 ->
        {0, report(:forward, delta_ms, threshold_seconds)}

      true ->
        {0, nil}
    end
  end

  @doc "Whether `value` fits a Postgres bigint as a nonnegative instant."
  @spec valid_instant?(term()) :: boolean()
  def valid_instant?(value), do: is_integer(value) and value >= 0 and value <= @max_bigint

  @doc "Whether `value` is a `{numerator, denominator}` rate of positive bigints."
  @spec valid_rate?(term()) :: boolean()
  def valid_rate?({num, den}),
    do: is_integer(num) and is_integer(den) and num in 1..@max_bigint and den in 1..@max_bigint

  def valid_rate?(_value), do: false

  defp report(direction, delta_ms, threshold_seconds) do
    %{
      direction: direction,
      delta_ms: delta_ms,
      delta_seconds: div(delta_ms, 1000),
      threshold_seconds: threshold_seconds
    }
  end

  defp remainder(state), do: {state.remainder_numerator, state.remainder_denominator}
  defp rate(state), do: {state.rate_numerator, state.rate_denominator}
end
