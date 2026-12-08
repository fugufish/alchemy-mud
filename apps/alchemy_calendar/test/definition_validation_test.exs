defmodule AlchemyCalendar.DefinitionValidationTest do
  use ExUnit.Case, async: false

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Alchemy.Repo)
  end

  defp create(world_id, attrs),
    do: apply(Module.concat(["AlchemyCalendar"]), :create_revision, [world_id, attrs])

  defp get(world_id, revision),
    do: apply(Module.concat(["AlchemyCalendar"]), :get_revision, [world_id, revision])

  defp rejects(attrs, field, opts \\ []) do
    assert {:error, %Ecto.Changeset{} = changeset} = create("w-val", attrs)
    errors = CalendarFixtures.errors_on(changeset)
    assert Map.has_key?(errors, field), "expected #{field} error, got #{inspect(errors)}"

    if opts != [] do
      assert Enum.any?(errors[field], fn {_message, actual} ->
               Enum.all?(opts, fn {key, value} -> actual[key] == value end)
             end)
    end

    assert CalendarFixtures.revision_count() == 0
    errors
  end

  test "rejects zero hours_per_day, negative minutes_per_hour, zero/negative month day counts, and an empty months list, each with no partial save" do
    attrs = CalendarFixtures.valid_attrs()
    rejects(%{attrs | hours_per_day: 0}, :hours_per_day)
    rejects(%{attrs | minutes_per_hour: -1}, :minutes_per_hour)

    for days <- [0, -2] do
      errors =
        rejects(%{attrs | months: [{"Frost", 3}, {"Thaw", days}, {"Sun", 4}]}, :months,
          index: 1,
          field: :days
        )

      assert length(errors.months) == 1
    end

    rejects(%{attrs | months: []}, :months)
    rejects(%{attrs | hours_per_day: "4"}, :hours_per_day)
    rejects(%{attrs | months: [{"Frost", 3}, {"Thaw", "2"}, {"Sun", 4}]}, :months, index: 1)
  end

  test "rejects an empty weekday cycle with no partial save" do
    rejects(%{CalendarFixtures.valid_attrs() | weekdays: []}, :weekdays)
  end

  test "rejects missing or overlapping season ranges with no partial save" do
    attrs = CalendarFixtures.valid_attrs()
    rejects(%{attrs | seasons: [{"Cold", 1, 3}, {"Warm", 5, 9}]}, :seasons)
    rejects(%{attrs | seasons: [{"Cold", 1, 4}, {"Warm", 4, 9}]}, :seasons)
  end

  test "reports a blank season name at the submitted index, before tiling sort" do
    attrs = CalendarFixtures.valid_attrs()

    errors =
      rejects(%{attrs | seasons: [{"Warm", 5, 9}, {"", 1, 4}]}, :seasons, index: 1, field: :name)

    refute Enum.any?(errors.seasons, fn {_message, opts} -> opts[:index] == 0 end)

    rejects(%{attrs | seasons: [{"Warm", 5, 9}, {"Cold", "1", 4}]}, :seasons,
      index: 1,
      field: :start_day
    )
  end

  test "rejects an impossible holiday date with no partial save" do
    attrs = CalendarFixtures.valid_attrs()
    rejects(%{attrs | holidays: [{"Bad", 2, 3}]}, :holidays, index: 0)
    rejects(%{attrs | holidays: [{"Bad", 4, 1}]}, :holidays, index: 0)
    rejects(%{attrs | holidays: [{"First", 3, 2}, {"Second", 3, 2}]}, :holidays, index: 1)
  end

  test "rejects unordered phase boundaries or a boundary outside the valid minute-of-day range, with no partial save" do
    attrs = CalendarFixtures.valid_attrs()
    rejects(%{attrs | dusk_start: 8}, :dusk_start)
    rejects(%{attrs | night_start: 40}, :night_start)
    rejects(%{attrs | dawn_start: -1}, :dawn_start)
  end

  test "rejects integers above the Postgres integer maximum with no partial save" do
    attrs = CalendarFixtures.valid_attrs()
    rejects(%{attrs | hours_per_day: 3_000_000_000}, :hours_per_day)

    rejects(
      %{
        attrs
        | seasons: [],
          months: [{"Frost", 3}, {"Thaw", 3_000_000_000}, {"Sun", 4}]
      },
      :months,
      index: 1,
      field: :days
    )
  end

  test "rejects a float scalar with a single must-be-an-integer error" do
    errors = rejects(%{CalendarFixtures.valid_attrs() | hours_per_day: 4.0}, :hours_per_day)
    assert errors.hours_per_day == [{"must be an integer", []}]
  end

  test "returns nil for a non-binary world id or a non-integer revision" do
    assert get(:not_binary, 1) == nil
    assert get("w-val", :not_integer) == nil
  end

  test "accepts tuple and map inputs and an empty season list" do
    assert {:ok, first} = create("w-tuples", CalendarFixtures.valid_attrs())
    assert first.revision == 1

    attrs = CalendarFixtures.valid_attrs()

    string_attrs = %{
      "months" =>
        Enum.map(attrs.months, fn {name, days} -> %{"name" => name, "days" => days} end),
      "seasons" =>
        Enum.map(attrs.seasons, fn {name, start_day, end_day} ->
          %{"name" => name, "start_day" => start_day, "end_day" => end_day}
        end),
      "holidays" =>
        Enum.map(attrs.holidays, fn {name, month, day} ->
          %{"name" => name, "month" => month, "day" => day}
        end)
    }

    string_attrs =
      Enum.reduce(Map.drop(attrs, [:months, :seasons, :holidays]), string_attrs, fn {key, value},
                                                                                    acc ->
        Map.put(acc, Atom.to_string(key), value)
      end)

    assert {:ok, second} = create("w-maps", string_attrs)
    assert second.revision == 1
    assert {:ok, empty_seasons} = create("w-empty-seasons", %{attrs | seasons: []})
    assert empty_seasons.seasons == []
  end

  test "preserves valid world IDs verbatim and rejects blank, overlong, and invalid UTF-8 IDs" do
    attrs = CalendarFixtures.valid_attrs()
    assert {:ok, padded} = create(" w-pad ", attrs)
    assert padded.world_id == " w-pad "
    assert get(" w-pad ", 1).id == padded.id
    assert get("w-pad", 1) == nil

    for invalid <- ["   ", String.duplicate("x", 256), <<0xFF>>, <<0>>, "w" <> <<0>> <> "x"] do
      assert {:error, %Ecto.Changeset{} = changeset} = create(invalid, attrs)
      assert Map.has_key?(CalendarFixtures.errors_on(changeset), :world_id)
    end

    assert get(<<0>>, 1) == nil
    assert get("w" <> <<0>> <> "x", 1) == nil
    assert CalendarFixtures.revision_count() == 1
  end

  test "rejects names PostgreSQL text cannot store (NUL byte, invalid UTF-8) as changeset errors" do
    attrs = CalendarFixtures.valid_attrs()

    for bad <- ["Fr" <> <<0>> <> "ost", <<0xFF>>] do
      cases = [
        {:months, 0, %{attrs | months: [{bad, 3}, {"Thaw", 2}, {"Sun", 4}]}},
        {:weekdays, 1, %{attrs | weekdays: ["One", bad, "Three", "Four"]}},
        {:seasons, 0, %{attrs | seasons: [{bad, 1, 3}, {"Warm", 4, 7}, {"Cold", 8, 9}]}},
        {:holidays, 0, %{attrs | holidays: [{bad, 3, 2}]}}
      ]

      for {field, index, invalid_attrs} <- cases do
        assert {:error, %Ecto.Changeset{} = changeset} = create("w-bad-text", invalid_attrs)
        assert {"is invalid", opts} = changeset.errors[field]
        assert opts[:index] == index
      end
    end

    assert CalendarFixtures.revision_count() == 0
  end

  test "a concurrent duplicate revision is a changeset error from the unique index" do
    world_id = "w-uniq-#{System.unique_integer([:positive])}"
    attrs = CalendarFixtures.valid_attrs()
    parent = self()

    on_exit(fn ->
      Ecto.Adapters.SQL.Sandbox.unboxed_run(Alchemy.Repo, fn ->
        Alchemy.Repo.query!("DELETE FROM calendar_revisions WHERE world_id = $1", [world_id])
      end)
    end)

    holder =
      Task.async(fn ->
        Ecto.Adapters.SQL.Sandbox.unboxed_run(Alchemy.Repo, fn ->
          Alchemy.Repo.transaction(fn ->
            assert {:ok, _} = create(world_id, attrs)
            send(parent, :held)
            assert_receive(:release, 15_000)
          end)
        end)
      end)

    racer =
      Task.async(fn ->
        send(parent, {:racer_ready, self()})

        receive do
          :go ->
            Ecto.Adapters.SQL.Sandbox.unboxed_run(Alchemy.Repo, fn ->
              create(world_id, attrs)
            end)
        after
          15_000 -> exit(:racer_not_started)
        end
      end)

    try do
      assert_receive(:held, 5_000)
      assert_receive({:racer_ready, racer_pid}, 5_000)
      # max() has already run once insert/1 is entered, so committing the
      # holder now conflicts whether the INSERT is queued or already blocked.
      :erlang.trace(racer_pid, true, [:call])
      :erlang.trace_pattern({Alchemy.Repo, :insert, 1}, true, [])
      send(racer_pid, :go)
      assert_receive({:trace, ^racer_pid, :call, {Alchemy.Repo, :insert, [_]}}, 5_000)
      send(holder.pid, :release)

      assert {:ok, :release} = Task.await(holder, 5_000)
      assert {:error, %Ecto.Changeset{} = changeset} = Task.await(racer, 5_000)

      assert Enum.any?(CalendarFixtures.errors_on(changeset).revision, fn {_message, opts} ->
               opts[:constraint] == :unique and
                 opts[:constraint_name] == "calendar_revisions_world_id_revision_index"
             end)
    after
      send(holder.pid, :release)
      send(racer.pid, :go)
      :erlang.trace_pattern({Alchemy.Repo, :insert, 1}, false, [])

      if Process.alive?(racer.pid) do
        :erlang.trace(racer.pid, false, [:call])
      end
    end
  end

  test "rejects corrupt parallel arrays during hydration" do
    module = Module.concat(["AlchemyCalendar", "Definition"])

    definition =
      struct(module,
        month_names: ["Frost"],
        month_days: [],
        weekdays: ["One"],
        season_names: [],
        season_start_days: [],
        season_end_days: [],
        holiday_names: [],
        holiday_months: [],
        holiday_days: []
      )

    assert_raise ArgumentError, fn -> apply(module, :hydrate, [definition]) end
  end
end
