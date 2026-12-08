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
end
