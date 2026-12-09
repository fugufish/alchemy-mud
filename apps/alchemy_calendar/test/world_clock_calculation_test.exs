defmodule AlchemyCalendar.WorldClock.CalculationTest do
  use ExUnit.Case, async: true

  alias AlchemyCalendar.Conversion
  alias AlchemyCalendar.WorldClock.Calculation
  alias AlchemyCalendar.WorldClock.State
  alias AlchemyCalendar.WorldClock.View

  @max_bigint 9_223_372_036_854_775_807
  @day_seconds 86_400

  defp state(overrides \\ []) do
    struct!(
      %State{
        world_id: "w-test",
        revision: 1,
        instant_minutes: 0,
        remainder_numerator: 0,
        remainder_denominator: 1,
        epoch_year: 1,
        rate_numerator: 1,
        rate_denominator: 1,
        paused: false
      },
      overrides
    )
  end

  describe "advance/4" do
    test "one real second at the default rate is one game minute" do
      assert Calculation.advance(0, {0, 1}, 1_000, {1, 1}) == {:ok, {1, {0, 1}}}
    end

    test "floors the whole minutes and carries the reduced fraction" do
      assert Calculation.advance(0, {0, 1}, 2_500, {1, 1}) == {:ok, {2, {1, 2}}}
      assert Calculation.advance(7, {0, 1}, 999, {1, 1}) == {:ok, {7, {999, 1000}}}
      assert Calculation.advance(0, {0, 1}, 1_000, {1, 2}) == {:ok, {0, {1, 2}}}
    end

    test "repeated folds lose no sub-minute time" do
      folded =
        Enum.reduce(1..10, {0, {0, 1}}, fn _, {instant, remainder} ->
          {:ok, next} = Calculation.advance(instant, remainder, 300, {1, 1})
          next
        end)

      assert folded == {3, {0, 1}}

      # A third of a minute per fold at rate 1/3 per second.
      folded =
        Enum.reduce(1..3, {0, {0, 1}}, fn _, {instant, remainder} ->
          {:ok, next} = Calculation.advance(instant, remainder, 1_000, {1, 3})
          next
        end)

      assert folded == {1, {0, 1}}
    end

    test "a rate change keeps the exact remainder from the old rate" do
      {:ok, {instant, remainder}} = Calculation.advance(0, {0, 1}, 1_500, {1, 2})
      assert {instant, remainder} == {0, {3, 4}}

      # 3/4 + 1000 * 1 / (7 * 1000) = 3/4 + 1/7 = 25/28
      assert Calculation.advance(instant, remainder, 1_000, {1, 7}) == {:ok, {0, {25, 28}}}
      # 3/4 + 500 * 3 / 1000 = 3/4 + 3/2 = 9/4
      assert Calculation.advance(instant, remainder, 500, {3, 1}) == {:ok, {2, {1, 4}}}
    end

    test "zero elapsed leaves the checkpoint unchanged" do
      assert Calculation.advance(5, {1, 2}, 0, {3, 1}) == {:ok, {5, {1, 2}}}
    end

    test "rejects an instant or denominator beyond bigint" do
      assert Calculation.advance(@max_bigint, {0, 1}, 999, {1, 1}) ==
               {:ok, {@max_bigint, {999, 1000}}}

      assert Calculation.advance(@max_bigint, {0, 1}, 1_000, {1, 1}) == {:error, :overflow}

      assert Calculation.advance(0, {0, 1}, 1, {1, @max_bigint}) == {:error, :overflow}
    end
  end

  describe "fold/2" do
    test "folds a running state into instant and remainder" do
      assert {:ok, folded} = Calculation.fold(state(instant_minutes: 10), 2_500)

      assert {folded.instant_minutes, folded.remainder_numerator, folded.remainder_denominator} ==
               {12, 1, 2}
    end

    test "a paused state folds zero" do
      paused = state(instant_minutes: 10, remainder_numerator: 1, remainder_denominator: 2)
      paused = %{paused | paused: true}
      assert Calculation.fold(paused, 1_000_000) == {:ok, paused}
    end

    test "returns an overflow error instead of a truncated state" do
      assert Calculation.fold(state(instant_minutes: @max_bigint), 1_000) == {:error, :overflow}
    end
  end

  describe "current_instant/2" do
    test "adds the carried fraction to current elapsed before flooring" do
      checkpoint = state(instant_minutes: 2, remainder_numerator: 1, remainder_denominator: 2)
      assert Calculation.current_instant(checkpoint, 0) == 2
      assert Calculation.current_instant(checkpoint, 499) == 2
      assert Calculation.current_instant(checkpoint, 500) == 3
      assert Calculation.current_instant(checkpoint, 10_000) == 12
    end

    test "uses the state's rate" do
      assert Calculation.current_instant(state(rate_numerator: 3, rate_denominator: 2), 1_000) ==
               1

      assert Calculation.current_instant(state(rate_numerator: 3, rate_denominator: 2), 2_000) ==
               3
    end

    test "a paused clock does not advance" do
      paused = %{
        state(instant_minutes: 4, remainder_numerator: 9, remainder_denominator: 10)
        | paused: true
      }

      assert Calculation.current_instant(paused, 60_000) == 4
    end
  end

  describe "offline_elapsed/3" do
    @anchor ~U[2026-03-01 12:00:00.000000Z]

    test "forward within the threshold applies elapsed without a report" do
      observed = DateTime.add(@anchor, 2_500, :millisecond)
      assert Calculation.offline_elapsed(@anchor, observed, @day_seconds) == {2_500, nil}
    end

    test "exactly the threshold is not reported" do
      observed = DateTime.add(@anchor, @day_seconds, :second)

      assert Calculation.offline_elapsed(@anchor, observed, @day_seconds) ==
               {@day_seconds * 1_000, nil}
    end

    test "a forward jump above the threshold applies full elapsed and reports" do
      jump_seconds = 2 * @day_seconds + 30
      observed = DateTime.add(@anchor, jump_seconds, :second)

      assert Calculation.offline_elapsed(@anchor, observed, @day_seconds) ==
               {jump_seconds * 1_000,
                %{
                  direction: :forward,
                  delta_ms: jump_seconds * 1_000,
                  delta_seconds: jump_seconds,
                  threshold_seconds: @day_seconds
                }}

      just_over = DateTime.add(@anchor, @day_seconds * 1_000 + 1, :millisecond)

      assert {_, %{direction: :forward}} =
               Calculation.offline_elapsed(@anchor, just_over, @day_seconds)
    end

    test "a backward jump clamps elapsed to zero and reports" do
      observed = DateTime.add(@anchor, -3_602_500, :millisecond)

      assert Calculation.offline_elapsed(@anchor, observed, @day_seconds) ==
               {0,
                %{
                  direction: :backward,
                  delta_ms: -3_602_500,
                  delta_seconds: -3_602,
                  threshold_seconds: @day_seconds
                }}

      tiny = DateTime.add(@anchor, -1, :millisecond)

      assert {0, %{direction: :backward}} =
               Calculation.offline_elapsed(@anchor, tiny, @day_seconds)
    end

    test "sub-millisecond differences are truncated, never negative elapsed" do
      observed = DateTime.add(@anchor, 1_500, :microsecond)
      assert Calculation.offline_elapsed(@anchor, observed, @day_seconds) == {1, nil}
    end
  end

  describe "View.build/3" do
    test "shifts only the displayed year by the epoch" do
      definition = CalendarFixtures.definition()
      clock = state(instant_minutes: 98, epoch_year: 12)

      assert {:ok, %View{} = view} = View.build(clock, definition, 0)
      {:ok, unshifted} = Conversion.convert(definition, 98)

      assert view.instant == 98
      assert view.revision == 1
      assert view.rate == {1, 1}
      assert view.paused == false
      assert view.moment == %{unshifted | year: unshifted.year + 11}
    end

    test "the default epoch leaves the T46 moment unchanged" do
      definition = CalendarFixtures.definition()
      {:ok, view} = View.build(state(), definition, 0)
      assert view.moment == elem(Conversion.convert(definition, 0), 1)
      assert view.moment.year == 1
    end

    test "uses the running instant including carried fraction" do
      definition = CalendarFixtures.definition()

      clock = %{
        state(
          instant_minutes: 2,
          remainder_numerator: 1,
          remainder_denominator: 2,
          rate_numerator: 3
        )
        | paused: true
      }

      {:ok, paused} = View.build(clock, definition, 10_000)

      assert {paused.instant, paused.moment.instant, paused.paused, paused.rate} ==
               {2, 2, true, {3, 1}}

      {:ok, running} = View.build(%{clock | paused: false}, definition, 1_000)
      assert {running.instant, running.moment.instant} == {5, 5}
    end

    test "rejects a definition from another revision" do
      definition = CalendarFixtures.definition()

      assert View.build(state(revision: 2), definition, 0) == {:error, :revision_mismatch}
      assert View.build(state(world_id: "other"), definition, 0) == {:error, :revision_mismatch}
    end
  end
end
