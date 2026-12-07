defmodule AlchemyCore.EntityStoreMigrationTest do
  # S1–S2: the entities migration on a scratch database, including rollback.
  use ExUnit.Case, async: false

  alias AlchemyCore.EntityStoreCase

  @entities_version 20_261_207_000_000

  @entity_columns %{
    "id" => %{data_type: "uuid", nullable: "NO", default: nil},
    "type" => %{data_type: "text", nullable: "NO", default: nil},
    "parent_id" => %{data_type: "uuid", nullable: "YES", default: nil},
    "owner_plugin" => %{data_type: "text", nullable: "YES", default: nil},
    "lock_version" => %{data_type: "integer", nullable: "NO", default: :contains_zero},
    "quarantined_at" => %{data_type: "timestamp with time zone", nullable: "YES", default: nil}
  }

  @component_columns %{
    "entity_id" => %{data_type: "uuid", nullable: "NO", default: nil},
    "key" => %{data_type: "text", nullable: "NO", default: nil},
    "schema_version" => %{data_type: "integer", nullable: "NO", default: nil},
    "data" => %{data_type: "jsonb", nullable: "NO", default: nil},
    "updated_at" => %{data_type: "timestamp with time zone", nullable: "NO", default: nil}
  }

  setup do
    %{repo: EntityStoreCase.start_repo!()}
  end

  test "S1 creates entities and entity_components with the contract columns", %{repo: repo} do
    path = Ecto.Migrator.migrations_path(Alchemy.Repo)
    Ecto.Migrator.run(repo, path, :up, all: true)

    assert_columns(repo, "entities", @entity_columns)
    assert_columns(repo, "entity_components", @component_columns)

    assert primary_key(repo, "entities") == ["id"]
    assert primary_key(repo, "entity_components") == ["entity_id", "key"]

    assert foreign_keys(repo, "entities") == [
             %{
               column: "parent_id",
               referenced_table: "entities",
               referenced_column: "id",
               delete_rule: "NO ACTION"
             }
           ]

    assert foreign_keys(repo, "entity_components") == [
             %{
               column: "entity_id",
               referenced_table: "entities",
               referenced_column: "id",
               delete_rule: "CASCADE"
             }
           ]
  end

  test "S2 rolls 20261207000000 back and leaves notifier_messages", %{repo: repo} do
    path = Ecto.Migrator.migrations_path(Alchemy.Repo)
    Ecto.Migrator.run(repo, path, :up, all: true)

    assert @entities_version in schema_versions(repo)

    down =
      try do
        {:ok, Ecto.Migrator.run(repo, path, :down, to: @entities_version)}
      rescue
        exception -> {:raised, Exception.message(exception)}
      end

    assert {:ok, _} = down
    refute @entities_version in schema_versions(repo)
    assert regclass(repo, "entities") == nil
    assert regclass(repo, "entity_components") == nil
    assert regclass(repo, "notifier_messages") != nil
  end

  defp assert_columns(repo, table, expected) do
    actual = columns(repo, table)

    assert MapSet.new(Map.keys(actual)) == MapSet.new(Map.keys(expected)),
           "#{table} columns were #{inspect(Enum.sort(Map.keys(actual)))}"

    Enum.each(expected, fn {name, spec} ->
      column = Map.fetch!(actual, name)

      assert column.data_type == spec.data_type,
             "#{table}.#{name} data_type #{inspect(column.data_type)}"

      assert column.is_nullable == spec.nullable,
             "#{table}.#{name} is_nullable #{inspect(column.is_nullable)}"

      assert_default(table, name, column.column_default, spec.default)
    end)
  end

  defp assert_default(table, name, actual, :contains_zero) do
    assert is_binary(actual) and String.contains?(actual, "0"),
           "#{table}.#{name} column_default #{inspect(actual)} does not contain 0"
  end

  defp assert_default(table, name, actual, nil) do
    assert actual == nil, "#{table}.#{name} column_default #{inspect(actual)}"
  end

  defp columns(repo, table) do
    %{rows: rows} =
      repo.query!(
        """
        SELECT column_name, data_type, is_nullable, column_default
        FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = $1
        """,
        [table]
      )

    Map.new(rows, fn [name, data_type, is_nullable, column_default] ->
      {name, %{data_type: data_type, is_nullable: is_nullable, column_default: column_default}}
    end)
  end

  defp primary_key(repo, table) do
    %{rows: rows} =
      repo.query!(
        """
        SELECT kcu.column_name
        FROM information_schema.table_constraints AS tc
        JOIN information_schema.key_column_usage AS kcu
          ON tc.constraint_catalog = kcu.constraint_catalog
         AND tc.constraint_schema = kcu.constraint_schema
         AND tc.constraint_name = kcu.constraint_name
         AND tc.table_schema = kcu.table_schema
         AND tc.table_name = kcu.table_name
        WHERE tc.table_schema = 'public'
          AND tc.table_name = $1
          AND tc.constraint_type = 'PRIMARY KEY'
        ORDER BY kcu.ordinal_position
        """,
        [table]
      )

    Enum.map(rows, fn [name] -> name end)
  end

  defp foreign_keys(repo, table) do
    %{rows: rows} =
      repo.query!(
        """
        SELECT kcu.column_name, ccu.table_name, ccu.column_name, rc.delete_rule
        FROM information_schema.table_constraints AS tc
        JOIN information_schema.key_column_usage AS kcu
          ON tc.constraint_catalog = kcu.constraint_catalog
         AND tc.constraint_schema = kcu.constraint_schema
         AND tc.constraint_name = kcu.constraint_name
         AND tc.table_schema = kcu.table_schema
         AND tc.table_name = kcu.table_name
        JOIN information_schema.referential_constraints AS rc
          ON tc.constraint_catalog = rc.constraint_catalog
         AND tc.constraint_schema = rc.constraint_schema
         AND tc.constraint_name = rc.constraint_name
        JOIN information_schema.constraint_column_usage AS ccu
          ON rc.unique_constraint_catalog = ccu.constraint_catalog
         AND rc.unique_constraint_schema = ccu.constraint_schema
         AND rc.unique_constraint_name = ccu.constraint_name
        WHERE tc.table_schema = 'public'
          AND tc.table_name = $1
          AND tc.constraint_type = 'FOREIGN KEY'
        ORDER BY kcu.ordinal_position, ccu.column_name
        """,
        [table]
      )

    Enum.map(rows, fn [column, referenced_table, referenced_column, delete_rule] ->
      %{
        column: column,
        referenced_table: referenced_table,
        referenced_column: referenced_column,
        delete_rule: delete_rule
      }
    end)
  end

  defp schema_versions(repo) do
    %{rows: rows} = repo.query!("SELECT version FROM schema_migrations")
    Enum.map(rows, fn [version] -> version end)
  end

  defp regclass(repo, name) do
    %{rows: [[value]]} = repo.query!("SELECT to_regclass($1)", [name])
    value
  end
end
