defmodule AlchemyCalendar.MigrationTest do
  use ExUnit.Case, async: false

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Alchemy.Repo)
  end

  test "migrates calendar tables under the umbrella repo" do
    assert Alchemy.Repo.config()[:port] == System.fetch_env!("DB_PORT") |> String.to_integer()

    assert %{rows: [[name]]} =
             Alchemy.Repo.query!("SELECT to_regclass('calendar_revisions')::text", [])

    assert name == "calendar_revisions"

    versions =
      Alchemy.Repo.query!("SELECT version FROM schema_migrations", []).rows
      |> List.flatten()

    assert 20_261_204_000_000 in versions
    assert 20_261_207_004_600 in versions

    assert %{rows: [[index_definition]]} =
             Alchemy.Repo.query!(
               "SELECT indexdef FROM pg_indexes WHERE tablename = 'calendar_revisions' AND indexname = 'calendar_revisions_world_id_revision_index'",
               []
             )

    assert index_definition =~ "UNIQUE INDEX"
    assert index_definition =~ "(world_id, revision)"
  end

  test "migrates the plugin-owned world_clocks table with a unique world and composite revision key" do
    assert %{rows: [[name]]} =
             Alchemy.Repo.query!("SELECT to_regclass('world_clocks')::text", [])

    assert name == "world_clocks"

    versions =
      Alchemy.Repo.query!("SELECT version FROM schema_migrations", []).rows
      |> List.flatten()

    assert 20_261_209_004_800 in versions

    columns =
      Alchemy.Repo.query!(
        "SELECT column_name, data_type, is_nullable FROM information_schema.columns WHERE table_name = 'world_clocks'",
        []
      ).rows
      |> Map.new(fn [column, type, nullable] -> {column, {type, nullable}} end)

    for {column, type} <- [
          {"world_id", "text"},
          {"instant_minutes", "bigint"},
          {"remainder_numerator", "bigint"},
          {"remainder_denominator", "bigint"},
          {"anchor_utc", "timestamp without time zone"},
          {"revision", "integer"},
          {"epoch_year", "integer"},
          {"rate_numerator", "bigint"},
          {"rate_denominator", "bigint"},
          {"paused", "boolean"},
          {"inserted_at", "timestamp without time zone"},
          {"updated_at", "timestamp without time zone"}
        ] do
      assert columns[column] == {type, "NO"}, "#{column}: #{inspect(columns[column])}"
    end

    unique_world_indexes =
      Alchemy.Repo.query!(
        "SELECT indexdef FROM pg_indexes WHERE tablename = 'world_clocks'",
        []
      ).rows
      |> List.flatten()
      |> Enum.filter(&(&1 =~ "UNIQUE INDEX" and &1 =~ "(world_id)"))

    assert [_] = unique_world_indexes

    foreign_keys =
      Alchemy.Repo.query!(
        "SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conrelid = 'world_clocks'::regclass AND contype = 'f'",
        []
      ).rows
      |> List.flatten()

    assert "FOREIGN KEY (world_id, revision) REFERENCES calendar_revisions(world_id, revision)" in foreign_keys
  end

  test "world_clocks constraints reject invalid rows" do
    {:ok, _} =
      apply(Module.concat(["AlchemyCalendar"]), :create_revision, [
        "w-constraints",
        CalendarFixtures.valid_attrs()
      ])

    valid = %{
      world_id: "w-constraints",
      instant_minutes: 0,
      remainder_numerator: 0,
      remainder_denominator: 1,
      revision: 1,
      epoch_year: 1,
      rate_numerator: 1,
      rate_denominator: 1
    }

    for {overrides, code} <- [
          {%{instant_minutes: -1}, :check_violation},
          {%{remainder_numerator: -1}, :check_violation},
          {%{remainder_denominator: 0}, :check_violation},
          {%{remainder_numerator: 2, remainder_denominator: 2}, :check_violation},
          {%{epoch_year: 0}, :check_violation},
          {%{rate_numerator: 0}, :check_violation},
          {%{rate_denominator: 0}, :check_violation},
          {%{revision: 2}, :foreign_key_violation},
          {%{world_id: "w-no-calendar"}, :foreign_key_violation}
        ] do
      assert insert_clock(Map.merge(valid, overrides)) == {:error, {:rejected, code}},
             inspect(overrides)
    end

    assert insert_clock(valid) == {:error, :accepted}

    assert {:ok, _} = Alchemy.Repo.transaction(fn -> {:ok, _} = do_insert_clock(valid) end)
    assert insert_clock(valid) == {:error, {:rejected, :unique_violation}}
  end

  defp insert_clock(attrs) do
    Alchemy.Repo.transaction(fn ->
      case do_insert_clock(attrs) do
        {:ok, _} -> Alchemy.Repo.rollback(:accepted)
        {:error, %Postgrex.Error{postgres: %{code: code}}} -> Alchemy.Repo.rollback({:rejected, code})
      end
    end)
  end

  defp do_insert_clock(attrs) do
    Alchemy.Repo.query(
      """
      INSERT INTO world_clocks
        (world_id, instant_minutes, remainder_numerator, remainder_denominator, anchor_utc,
         revision, epoch_year, rate_numerator, rate_denominator, paused, inserted_at, updated_at)
      VALUES ($1, $2, $3, $4, now(), $5, $6, $7, $8, false, now(), now())
      """,
      [
        attrs.world_id,
        attrs.instant_minutes,
        attrs.remainder_numerator,
        attrs.remainder_denominator,
        attrs.revision,
        attrs.epoch_year,
        attrs.rate_numerator,
        attrs.rate_denominator
      ]
    )
  end
end
