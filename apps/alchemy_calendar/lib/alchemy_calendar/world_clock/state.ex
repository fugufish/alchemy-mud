defmodule AlchemyCalendar.WorldClock.State do
  @moduledoc """
  One persisted world clock checkpoint.

  `instant_minutes` plus the fraction
  `remainder_numerator / remainder_denominator` is the game time at
  `anchor_utc`. The fraction is kept reduced with
  `0 <= remainder_numerator < remainder_denominator`. The game rate is
  `rate_numerator / rate_denominator` game minutes per real second.
  `(world_id, revision)` names an existing calendar revision.
  """

  use Ecto.Schema

  import Ecto.Changeset

  schema "world_clocks" do
    field(:world_id, :string)
    field(:revision, :integer)
    field(:instant_minutes, :integer, default: 0)
    field(:remainder_numerator, :integer, default: 0)
    field(:remainder_denominator, :integer, default: 1)
    field(:anchor_utc, :utc_datetime_usec)
    field(:epoch_year, :integer, default: 1)
    field(:rate_numerator, :integer, default: 1)
    field(:rate_denominator, :integer, default: 1)
    field(:paused, :boolean, default: false)

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  # Postgres bigint and integer bounds.
  @max_bigint 9_223_372_036_854_775_807
  @max_integer 2_147_483_647

  @fields [
    :world_id,
    :revision,
    :instant_minutes,
    :remainder_numerator,
    :remainder_denominator,
    :anchor_utc,
    :epoch_year,
    :rate_numerator,
    :rate_denominator,
    :paused
  ]

  @integer_fields [
    :revision,
    :instant_minutes,
    :remainder_numerator,
    :remainder_denominator,
    :epoch_year,
    :rate_numerator,
    :rate_denominator
  ]

  @doc """
  Validates a clock row before it is written.

  `world_id` follows the calendar revision rules: valid UTF-8 with no NUL,
  not blank, at most 255 bytes, stored verbatim. Integers are not coerced
  from strings, and every bound the database checks is checked here first.
  """
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(%__MODULE__{} = state, attrs) when is_map(attrs) do
    non_integers = Enum.filter(@integer_fields, &non_integer_attr?(attrs, &1))
    castable = Map.drop(attrs, non_integers ++ Enum.map(non_integers, &Atom.to_string/1))

    state
    |> cast(castable, @fields, empty_values: [])
    |> validate_required(@fields -- non_integers)
    |> reject_non_integers(non_integers)
    |> validate_world_id()
    |> validate_number(:revision, greater_than: 0, less_than_or_equal_to: @max_integer)
    |> validate_number(:epoch_year, greater_than: 0, less_than_or_equal_to: @max_integer)
    |> validate_number(:instant_minutes,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: @max_bigint
    )
    |> validate_number(:remainder_numerator,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: @max_bigint
    )
    |> validate_number(:remainder_denominator,
      greater_than: 0,
      less_than_or_equal_to: @max_bigint
    )
    |> validate_number(:rate_numerator, greater_than: 0, less_than_or_equal_to: @max_bigint)
    |> validate_number(:rate_denominator, greater_than: 0, less_than_or_equal_to: @max_bigint)
    |> validate_remainder()
    |> unique_constraint(:world_id)
    |> foreign_key_constraint(:revision, name: :world_clocks_world_id_fkey)
    |> check_constraint(:instant_minutes, name: :world_clocks_instant_minutes_check)
    |> check_constraint(:remainder_numerator, name: :world_clocks_remainder_check)
    |> check_constraint(:remainder_denominator, name: :world_clocks_remainder_denominator_check)
    |> check_constraint(:revision, name: :world_clocks_revision_check)
    |> check_constraint(:epoch_year, name: :world_clocks_epoch_year_check)
    |> check_constraint(:rate_numerator, name: :world_clocks_rate_numerator_check)
    |> check_constraint(:rate_denominator, name: :world_clocks_rate_denominator_check)
  end

  defp non_integer_attr?(attrs, field) do
    case Map.fetch(attrs, field) do
      {:ok, value} ->
        not (is_integer(value) or is_nil(value))

      :error ->
        case Map.fetch(attrs, Atom.to_string(field)) do
          {:ok, value} -> not (is_integer(value) or is_nil(value))
          :error -> false
        end
    end
  end

  defp reject_non_integers(changeset, fields) do
    Enum.reduce(fields, changeset, &add_error(&2, &1, "must be an integer"))
  end

  defp validate_world_id(changeset) do
    validate_change(changeset, :world_id, fn :world_id, world_id ->
      cond do
        not String.valid?(world_id) or String.contains?(world_id, <<0>>) ->
          [world_id: "is invalid"]

        byte_size(world_id) > 255 ->
          [world_id: "must be at most 255 bytes"]

        String.trim(world_id) == "" ->
          [world_id: "can't be blank"]

        true ->
          []
      end
    end)
  end

  defp validate_remainder(changeset) do
    numerator = get_field(changeset, :remainder_numerator)
    denominator = get_field(changeset, :remainder_denominator)

    if is_integer(numerator) and is_integer(denominator) and denominator > 0 and
         numerator >= denominator do
      add_error(changeset, :remainder_numerator, "must be less than the remainder denominator")
    else
      changeset
    end
  end
end
