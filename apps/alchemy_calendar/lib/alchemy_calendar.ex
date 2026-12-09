defmodule AlchemyCalendar do
  @moduledoc """
  Validation and revision storage for calendar definitions.

  Writes run in one transaction. A revision whose `used_at` is set cannot
  be edited in place. `mark_used/1` sets that lock without changing
  `updated_at`.
  """

  import Ecto.Changeset
  import Ecto.Query

  alias Alchemy.Repo
  alias AlchemyCalendar.Definition
  alias AlchemyCalendar.Definition.Holiday
  alias AlchemyCalendar.Definition.Month
  alias AlchemyCalendar.Definition.Season

  @revision_index :calendar_revisions_world_id_revision_index

  # Postgres integer and integer[] columns are int4.
  @max_pg_integer 2_147_483_647

  @scalar_fields [
    :hours_per_day,
    :minutes_per_hour,
    :dawn_start,
    :day_start,
    :dusk_start,
    :night_start
  ]

  @phase_fields [:dawn_start, :day_start, :dusk_start, :night_start]

  @doc """
  Normalizes list inputs into structs, validates the non-identity fields,
  and puts the storage arrays.

  Integer scalars are accepted only when `is_integer/1` holds. List fields
  are never cast, because an `:integer` cast would turn `"1"` into `1`.
  """
  @spec changeset(Definition.t(), map()) :: Ecto.Changeset.t()
  def changeset(%Definition{} = definition, attrs) when is_map(attrs) do
    {castable, non_integers} = split_scalar_attrs(attrs)

    definition
    |> ensure_hydrated()
    |> cast(castable, @scalar_fields)
    |> validate_required(@scalar_fields -- non_integers)
    |> reject_non_integers(non_integers)
    |> validate_number(:hours_per_day, greater_than: 0, less_than_or_equal_to: @max_pg_integer)
    |> validate_number(:minutes_per_hour,
      greater_than: 0,
      less_than_or_equal_to: @max_pg_integer
    )
    |> apply_months(attrs)
    |> apply_weekdays(attrs)
    |> apply_seasons(attrs)
    |> apply_holidays(attrs)
    |> validate_phases()
    |> reject_locked_revision()
  end

  @doc """
  Inserts the next revision for `world_id`.

  Returns the hydrated definition, or a changeset. `world_id` is stored
  verbatim. One row is written, or none.
  """
  @spec create_revision(term(), map()) :: {:ok, Definition.t()} | {:error, Ecto.Changeset.t()}
  def create_revision(world_id, attrs) when is_map(attrs) do
    Repo.transaction(fn ->
      changeset =
        %Definition{}
        |> changeset(attrs)
        |> put_world_id(world_id)
        |> maybe_assign_revision(world_id)

      persist(changeset, &Repo.insert/1)
    end)
  end

  @doc """
  Updates an unused revision in place.

  Re-reads the row with a lock. Returns the hydrated definition, a
  changeset, `:revision_in_use`, or `:not_found`.
  """
  @spec update_revision(Definition.t(), map()) ::
          {:ok, Definition.t()}
          | {:error, Ecto.Changeset.t()}
          | {:error, :revision_in_use}
          | {:error, :not_found}
  def update_revision(%Definition{id: nil}, attrs) when is_map(attrs), do: {:error, :not_found}

  def update_revision(%Definition{id: id}, attrs) when is_map(attrs) do
    Repo.transaction(fn ->
      case lock_revision(id) do
        nil ->
          Repo.rollback(:not_found)

        %Definition{used_at: used_at} when not is_nil(used_at) ->
          Repo.rollback(:revision_in_use)

        %Definition{} = row ->
          row
          |> changeset(attrs)
          |> persist(&Repo.update/1)
      end
    end)
  end

  @doc """
  Sets `used_at` when it is still null.

  A repeat call returns the same `used_at` and `updated_at`. A missing row
  returns `{:error, :not_found}`.
  """
  @spec mark_used(Definition.t()) :: {:ok, Definition.t()} | {:error, :not_found}
  def mark_used(%Definition{id: nil}), do: {:error, :not_found}

  def mark_used(%Definition{id: id}) do
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)

    query =
      from(d in Definition,
        where: d.id == ^id and is_nil(d.used_at),
        update: [set: [used_at: ^now]],
        select: d
      )

    case Repo.update_all(query, []) do
      {1, [row]} ->
        {:ok, Definition.hydrate(row)}

      {0, _} ->
        case Repo.get(Definition, id) do
          nil -> {:error, :not_found}
          row -> {:ok, Definition.hydrate(row)}
        end
    end
  end

  @doc """
  The current game time of `world_id`; see `AlchemyCalendar.WorldClock.now/1`.
  """
  @spec now(String.t()) :: {:ok, AlchemyCalendar.WorldClock.View.t()} | {:error, term()}
  defdelegate now(world_id), to: AlchemyCalendar.WorldClock

  @doc """
  Returns the hydrated revision, or `nil` when no row matches.
  """
  @spec get_revision(term(), term()) :: Definition.t() | nil
  def get_revision(world_id, revision) when is_binary(world_id) and is_integer(revision) do
    if storable_text?(world_id) do
      Definition
      |> where([d], d.world_id == ^world_id and d.revision == ^revision)
      |> Repo.one()
      |> hydrate_row()
    else
      nil
    end
  end

  def get_revision(_world_id, _revision), do: nil

  defp persist(changeset, writer) do
    if changeset.valid? do
      case writer.(changeset) do
        {:ok, definition} -> Definition.hydrate(definition)
        {:error, changeset} -> Repo.rollback(changeset)
      end
    else
      Repo.rollback(changeset)
    end
  end

  defp maybe_assign_revision(changeset, world_id) do
    if changeset.valid? do
      changeset
      |> put_change(:revision, next_revision(world_id))
      |> unique_constraint(:revision, name: @revision_index)
    else
      changeset
    end
  end

  defp next_revision(world_id) do
    query = from(d in Definition, where: d.world_id == ^world_id)

    case Repo.aggregate(query, :max, :revision) do
      nil -> 1
      max_revision -> max_revision + 1
    end
  end

  defp lock_revision(id) do
    Definition
    |> where([d], d.id == ^id)
    |> lock("FOR UPDATE")
    |> Repo.one()
  end

  defp put_world_id(changeset, world_id) do
    cond do
      not storable_text?(world_id) ->
        add_error(changeset, :world_id, "is invalid")

      byte_size(world_id) > 255 ->
        add_error(changeset, :world_id, "must be at most 255 bytes")

      String.trim(world_id) == "" ->
        add_error(changeset, :world_id, "can't be blank")

      true ->
        put_change(changeset, :world_id, world_id)
    end
  end

  defp ensure_hydrated(%Definition{} = definition) do
    if stored_arrays?(definition) do
      Definition.hydrate(definition)
    else
      definition
    end
  end

  defp stored_arrays?(%Definition{} = definition) do
    Enum.all?(
      [
        definition.month_names,
        definition.month_days,
        definition.weekdays,
        definition.season_names,
        definition.season_start_days,
        definition.season_end_days,
        definition.holiday_names,
        definition.holiday_months,
        definition.holiday_days
      ],
      &is_list/1
    )
  end

  defp split_scalar_attrs(attrs) do
    Enum.reduce(@scalar_fields, {attrs, []}, fn field, {castable, rejected} ->
      case fetch_attr(attrs, field) do
        {:ok, value} when is_integer(value) or is_nil(value) ->
          {castable, rejected}

        {:ok, _value} ->
          {drop_scalar(castable, field), [field | rejected]}

        :error ->
          {castable, rejected}
      end
    end)
    |> then(fn {castable, rejected} -> {castable, Enum.reverse(rejected)} end)
  end

  defp drop_scalar(attrs, field), do: Map.drop(attrs, [field, Atom.to_string(field)])

  defp reject_non_integers(changeset, fields) do
    Enum.reduce(fields, changeset, fn field, changeset ->
      add_error(changeset, field, "must be an integer")
    end)
  end

  defp apply_months(changeset, attrs) do
    case fetch_attr(attrs, :months) do
      :error ->
        if updating?(changeset) do
          changeset
        else
          add_error(changeset, :months, "can't be blank")
        end

      {:ok, []} ->
        add_error(changeset, :months, "can't be blank")

      {:ok, months} ->
        case normalize_list(months, &normalize_month/1) do
          {:ok, months} ->
            changeset
            |> put_month_storage(months)
            |> validate_month_values(months)

          {:error, errors} ->
            add_entry_errors(changeset, :months, errors)
        end
    end
  end

  defp validate_month_values(changeset, months) do
    Enum.reduce(Enum.with_index(months), changeset, fn {month, index}, changeset ->
      cond do
        not storable_text?(month.name) ->
          add_error(changeset, :months, "is invalid", index: index, field: :name)

        blank?(month.name) ->
          add_error(changeset, :months, "can't be blank", index: index, field: :name)

        month.days <= 0 ->
          add_error(changeset, :months, "must be greater than 0", index: index, field: :days)

        month.days > @max_pg_integer ->
          add_error(changeset, :months, "must be less than or equal to #{@max_pg_integer}",
            index: index,
            field: :days
          )

        true ->
          changeset
      end
    end)
  end

  defp apply_weekdays(changeset, attrs) do
    case fetch_attr(attrs, :weekdays) do
      :error ->
        if updating?(changeset) do
          changeset
        else
          add_error(changeset, :weekdays, "can't be blank")
        end

      {:ok, []} ->
        add_error(changeset, :weekdays, "can't be blank")

      {:ok, weekdays} when is_list(weekdays) ->
        {names, errors} = normalize_weekdays(weekdays)

        if errors == [] do
          put_change(changeset, :weekdays, names)
        else
          Enum.reduce(errors, changeset, fn {index, message}, changeset ->
            add_error(changeset, :weekdays, message, index: index)
          end)
        end

      {:ok, _} ->
        add_error(changeset, :weekdays, "is invalid")
    end
  end

  defp normalize_weekdays(weekdays) do
    {names, errors} =
      Enum.reduce(Enum.with_index(weekdays), {[], []}, fn {name, index}, {names, errors} ->
        cond do
          not storable_text?(name) ->
            {names, [{index, "is invalid"} | errors]}

          blank?(name) ->
            {names, [{index, "can't be blank"} | errors]}

          true ->
            {[name | names], errors}
        end
      end)

    {Enum.reverse(names), Enum.reverse(errors)}
  end

  defp apply_seasons(changeset, attrs) do
    case resolve_optional_list(changeset, attrs, :seasons, &normalize_season/1) do
      {:keep, changeset} ->
        validate_season_coverage(changeset, get_field(changeset, :seasons) || [])

      {:invalid, changeset} ->
        changeset

      {:ok, seasons} ->
        # Name and bound errors keep the submitted index. Sort only for storage and tiling.
        changeset =
          changeset
          |> validate_names(seasons, :seasons, :name)
          |> validate_pg_bounds(seasons, :seasons, [:start_day, :end_day])

        if error?(changeset, :seasons) do
          changeset
        else
          seasons = Enum.sort_by(seasons, & &1.start_day)

          changeset
          |> put_season_storage(seasons)
          |> validate_season_coverage(seasons)
        end
    end
  end

  defp validate_season_coverage(changeset, seasons) do
    seasons = Enum.sort_by(seasons, & &1.start_day)

    case ready_months(changeset) do
      :error ->
        changeset

      {:ok, months} ->
        days_per_year = Enum.sum(Enum.map(months, & &1.days))

        if season_coverage_ok?(seasons, days_per_year) do
          changeset
        else
          add_error(changeset, :seasons, "must cover the year without gaps or overlaps")
        end
    end
  end

  defp season_coverage_ok?([], _days_per_year), do: true

  defp season_coverage_ok?(seasons, days_per_year) do
    Enum.all?(seasons, &season_in_year?(&1, days_per_year)) and tiles?(seasons, days_per_year)
  end

  defp season_in_year?(%Season{start_day: start_day, end_day: end_day}, days_per_year) do
    start_day >= 1 and start_day <= end_day and end_day <= days_per_year
  end

  defp tiles?([%Season{start_day: 1, end_day: end_day} | rest], days_per_year) do
    contiguous?(rest, end_day, days_per_year)
  end

  defp tiles?(_seasons, _days_per_year), do: false

  defp contiguous?([], previous_end, days_per_year), do: previous_end == days_per_year

  defp contiguous?(
         [%Season{start_day: start_day, end_day: end_day} | rest],
         previous_end,
         days_per_year
       ) do
    start_day == previous_end + 1 and contiguous?(rest, end_day, days_per_year)
  end

  defp contiguous?(_seasons, _previous_end, _days_per_year), do: false

  defp apply_holidays(changeset, attrs) do
    case resolve_optional_list(changeset, attrs, :holidays, &normalize_holiday/1) do
      {:keep, changeset} ->
        validate_holiday_dates(changeset, get_field(changeset, :holidays) || [])

      {:invalid, changeset} ->
        changeset

      {:ok, holidays} ->
        changeset =
          changeset
          |> put_holiday_storage(holidays)
          |> validate_names(holidays, :holidays, :name)
          |> validate_pg_bounds(holidays, :holidays, [:month, :day])

        if error?(changeset, :holidays) do
          changeset
        else
          validate_holiday_dates(changeset, holidays)
        end
    end
  end

  defp validate_holiday_dates(changeset, holidays) do
    case ready_months(changeset) do
      :error ->
        changeset

      {:ok, months} ->
        lengths = month_lengths(months)

        {changeset, _seen} =
          Enum.reduce(Enum.with_index(holidays), {changeset, MapSet.new()}, fn {holiday, index},
                                                                               {changeset, seen} ->
            key = {holiday.month, holiday.day}

            cond do
              not valid_holiday_date?(holiday, lengths) ->
                {add_error(changeset, :holidays, "is not a date in this calendar", index: index),
                 seen}

              MapSet.member?(seen, key) ->
                {add_error(changeset, :holidays, "is a duplicate date", index: index),
                 MapSet.put(seen, key)}

              true ->
                {changeset, MapSet.put(seen, key)}
            end
          end)

        changeset
    end
  end

  defp month_lengths(months) do
    Map.new(Enum.with_index(months, 1), fn {%Month{days: days}, index} -> {index, days} end)
  end

  defp valid_holiday_date?(%Holiday{month: month, day: day}, lengths) do
    case Map.get(lengths, month) do
      days when is_integer(days) -> day >= 1 and day <= days
      _ -> false
    end
  end

  defp validate_phases(changeset) do
    case minutes_per_day(changeset) do
      {:ok, minutes_per_day} ->
        # A day can be longer than an int4, but each boundary is stored in one.
        max_minute = min(minutes_per_day - 1, @max_pg_integer)
        values = Enum.map(@phase_fields, &get_field(changeset, &1))
        changeset = validate_phase_ranges(changeset, values, max_minute)

        if Enum.all?(values, &phase_in_range?(&1, max_minute)) do
          validate_phase_order(changeset, values)
        else
          changeset
        end

      :error ->
        changeset
    end
  end

  defp minutes_per_day(changeset) do
    hours = get_field(changeset, :hours_per_day)
    minutes = get_field(changeset, :minutes_per_hour)

    cond do
      error?(changeset, :hours_per_day) or error?(changeset, :minutes_per_hour) ->
        :error

      positive_pg_integer?(hours) and positive_pg_integer?(minutes) ->
        {:ok, hours * minutes}

      true ->
        :error
    end
  end

  defp validate_phase_ranges(changeset, values, max_minute) do
    @phase_fields
    |> Enum.zip(values)
    |> Enum.reduce(changeset, fn {field, value}, changeset ->
      if is_integer(value) and not phase_in_range?(value, max_minute) do
        add_error(changeset, field, "must be between 0 and #{max_minute}")
      else
        changeset
      end
    end)
  end

  defp validate_phase_order(changeset, values) do
    pair =
      @phase_fields
      |> Enum.zip(values)
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.find(fn [{_prev_field, previous}, {_field, value}] -> value <= previous end)

    case pair do
      nil ->
        changeset

      [{_prev_field, _previous}, {field, _value}] ->
        add_error(changeset, field, "must be greater than the previous phase boundary")
    end
  end

  defp phase_in_range?(value, max_minute) do
    is_integer(value) and value >= 0 and value <= max_minute
  end

  defp positive_pg_integer?(value) do
    is_integer(value) and value > 0 and value <= @max_pg_integer
  end

  defp validate_pg_bounds(changeset, entries, field, keys) do
    Enum.reduce(Enum.with_index(entries), changeset, fn {entry, index}, changeset ->
      Enum.reduce(keys, changeset, fn key, changeset ->
        case Map.get(entry, key) do
          value when is_integer(value) and value > @max_pg_integer ->
            add_error(changeset, field, "must be less than or equal to #{@max_pg_integer}",
              index: index,
              field: key
            )

          _value ->
            changeset
        end
      end)
    end)
  end

  defp reject_locked_revision(%{data: %Definition{used_at: used_at}} = changeset)
       when not is_nil(used_at) do
    add_error(changeset, :used_at, "revision is in use")
  end

  defp reject_locked_revision(changeset), do: changeset

  defp resolve_optional_list(changeset, attrs, field, normalizer) do
    case fetch_attr(attrs, field) do
      :error ->
        if updating?(changeset), do: {:keep, changeset}, else: {:ok, []}

      {:ok, []} ->
        {:ok, []}

      {:ok, entries} when is_list(entries) ->
        case normalize_list(entries, normalizer) do
          {:ok, entries} -> {:ok, entries}
          {:error, errors} -> {:invalid, add_entry_errors(changeset, field, errors)}
        end

      {:ok, _} ->
        {:invalid, add_error(changeset, field, "is invalid")}
    end
  end

  defp normalize_list(entries, normalizer) when is_list(entries) do
    {items, errors} =
      Enum.reduce(Enum.with_index(entries), {[], []}, fn {entry, index}, {items, errors} ->
        case normalizer.(entry) do
          {:ok, item} -> {[item | items], errors}
          {:error, opts} -> {items, [{index, opts} | errors]}
        end
      end)

    if errors == [] do
      {:ok, Enum.reverse(items)}
    else
      {:error, Enum.reverse(errors)}
    end
  end

  defp normalize_list(_entries, _normalizer), do: {:error, :not_a_list}

  defp add_entry_errors(changeset, field, :not_a_list) do
    add_error(changeset, field, "is invalid")
  end

  defp add_entry_errors(changeset, field, errors) do
    Enum.reduce(errors, changeset, fn {index, opts}, changeset ->
      add_error(changeset, field, "is invalid", [{:index, index} | opts])
    end)
  end

  defp validate_names(changeset, entries, field, name_field) do
    Enum.reduce(Enum.with_index(entries), changeset, fn {entry, index}, changeset ->
      name = Map.get(entry, name_field)

      cond do
        not storable_text?(name) ->
          add_error(changeset, field, "is invalid", index: index, field: name_field)

        blank?(name) ->
          add_error(changeset, field, "can't be blank", index: index, field: name_field)

        true ->
          changeset
      end
    end)
  end

  defp normalize_month({name, days}) do
    cond do
      not is_binary(name) -> {:error, [field: :name]}
      not is_integer(days) -> {:error, [field: :days]}
      true -> {:ok, %Month{name: name, days: days}}
    end
  end

  defp normalize_month(%{} = map) do
    with {:ok, name} <- fetch_map_key(map, :name),
         {:ok, days} <- fetch_map_key(map, :days) do
      normalize_month({name, days})
    else
      :error -> {:error, []}
    end
  end

  defp normalize_month(_entry), do: {:error, []}

  defp normalize_season({name, start_day, end_day}) do
    cond do
      not is_binary(name) -> {:error, [field: :name]}
      not is_integer(start_day) -> {:error, [field: :start_day]}
      not is_integer(end_day) -> {:error, [field: :end_day]}
      true -> {:ok, %Season{name: name, start_day: start_day, end_day: end_day}}
    end
  end

  defp normalize_season(%{} = map) do
    with {:ok, name} <- fetch_map_key(map, :name),
         {:ok, start_day} <- fetch_map_key(map, :start_day),
         {:ok, end_day} <- fetch_map_key(map, :end_day) do
      normalize_season({name, start_day, end_day})
    else
      :error -> {:error, []}
    end
  end

  defp normalize_season(_entry), do: {:error, []}

  defp normalize_holiday({name, month, day}) do
    cond do
      not is_binary(name) -> {:error, [field: :name]}
      not is_integer(month) -> {:error, [field: :month]}
      not is_integer(day) -> {:error, [field: :day]}
      true -> {:ok, %Holiday{name: name, month: month, day: day}}
    end
  end

  defp normalize_holiday(%{} = map) do
    with {:ok, name} <- fetch_map_key(map, :name),
         {:ok, month} <- fetch_map_key(map, :month),
         {:ok, day} <- fetch_map_key(map, :day) do
      normalize_holiday({name, month, day})
    else
      :error -> {:error, []}
    end
  end

  defp normalize_holiday(_entry), do: {:error, []}

  defp put_month_storage(changeset, months) do
    storage = list_storage(months, [], [])

    changeset
    |> put_change(:months, months)
    |> put_change(:month_names, storage.month_names)
    |> put_change(:month_days, storage.month_days)
  end

  defp put_season_storage(changeset, seasons) do
    storage = list_storage([], seasons, [])

    changeset
    |> put_change(:seasons, seasons)
    |> put_change(:season_names, storage.season_names)
    |> put_change(:season_start_days, storage.season_start_days)
    |> put_change(:season_end_days, storage.season_end_days)
  end

  defp put_holiday_storage(changeset, holidays) do
    storage = list_storage([], [], holidays)

    changeset
    |> put_change(:holidays, holidays)
    |> put_change(:holiday_names, storage.holiday_names)
    |> put_change(:holiday_months, storage.holiday_months)
    |> put_change(:holiday_days, storage.holiday_days)
  end

  defp list_storage(months, seasons, holidays) do
    Definition.to_storage(%Definition{months: months, seasons: seasons, holidays: holidays})
  end

  defp ready_months(changeset) do
    months = get_field(changeset, :months)

    cond do
      error?(changeset, :months) ->
        :error

      not is_list(months) or months == [] ->
        :error

      Enum.any?(months, fn
        %Month{days: days} -> not positive_pg_integer?(days)
        _month -> true
      end) ->
        :error

      true ->
        {:ok, months}
    end
  end

  defp fetch_attr(attrs, key) do
    string_key = Atom.to_string(key)

    cond do
      Map.has_key?(attrs, key) -> {:ok, Map.get(attrs, key)}
      Map.has_key?(attrs, string_key) -> {:ok, Map.get(attrs, string_key)}
      true -> :error
    end
  end

  defp fetch_map_key(map, key) do
    string_key = Atom.to_string(key)

    cond do
      Map.has_key?(map, key) -> {:ok, Map.get(map, key)}
      Map.has_key?(map, string_key) -> {:ok, Map.get(map, string_key)}
      true -> :error
    end
  end

  defp updating?(%Ecto.Changeset{data: %{id: id}}), do: not is_nil(id)

  defp error?(changeset, field), do: Keyword.has_key?(changeset.errors, field)

  defp blank?(value) when is_binary(value), do: String.trim(value) == ""

  # PostgreSQL `text` rejects invalid UTF-8 and the NUL byte, so both must be
  # changeset errors rather than database exceptions.
  defp storable_text?(value) when is_binary(value),
    do: String.valid?(value) and not String.contains?(value, <<0>>)

  defp storable_text?(_value), do: false

  defp hydrate_row(nil), do: nil
  defp hydrate_row(row), do: Definition.hydrate(row)
end
