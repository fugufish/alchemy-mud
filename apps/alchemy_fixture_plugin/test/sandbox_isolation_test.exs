defmodule AlchemyFixturePlugin.SandboxIsolationTest do
  # S5: mix test in this plugin app migrates core and the plugin, then the
  # SQL sandbox isolates each test's view of fixture_plugin_notes.
  use ExUnit.Case, async: false

  @core_baseline 20_261_204_000_000
  @plugin_notes 20_261_204_000_100

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Alchemy.Repo)
    :ok
  end

  test "runs under the umbrella repo config" do
    assert Alchemy.Repo.config()[:port] == String.to_integer(System.fetch_env!("DB_PORT"))
    assert Alchemy.Repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox
    assert Application.get_env(:alchemy_core, :ecto_repos) == [Alchemy.Repo]
  end

  test "records the core baseline and the plugin migration" do
    versions = schema_versions()

    assert @core_baseline in versions
    assert @plugin_notes in versions
    assert table_exists?("fixture_plugin_notes")
  end

  test "a sandboxed connection sees an empty notes table before inserting" do
    assert notes_count() == 0
    Alchemy.Repo.query!("INSERT INTO fixture_plugin_notes DEFAULT VALUES")
    assert notes_count() == 1
  end

  test "another sandboxed connection sees an empty notes table before inserting" do
    assert notes_count() == 0
    Alchemy.Repo.query!("INSERT INTO fixture_plugin_notes DEFAULT VALUES")
    assert notes_count() == 1
  end

  defp schema_versions do
    %{rows: rows} = Alchemy.Repo.query!("SELECT version FROM schema_migrations")
    Enum.map(rows, fn [version] -> version end)
  end

  defp notes_count do
    %{rows: [[count]]} = Alchemy.Repo.query!("SELECT count(*) FROM fixture_plugin_notes")
    count
  end

  defp table_exists?(table) do
    %{rows: [[exists?]]} =
      Alchemy.Repo.query!("SELECT to_regclass($1) IS NOT NULL", [table])

    exists?
  end
end
