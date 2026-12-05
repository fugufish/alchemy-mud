defmodule AlchemyCore.MigratorVersionCollisionTest do
  # S4: two plugins shipping the same migration version abort before either runs.
  use ExUnit.Case, async: false

  alias AlchemyCore.MigrationCase
  alias AlchemyCore.TestFixtures

  @version 20_000_104_000_000

  setup do
    TestFixtures.load([:collide_a, :collide_b])
    %{repo: MigrationCase.start_scratch_repo!()}
  end

  test "names both owners and leaves the database untouched", %{repo: repo} do
    migrator = MigrationCase.migrator!()
    apps = [TestFixtures.app(:collide_a), TestFixtures.app(:collide_b)]

    assert {:error, error} = migrator.up(repo, apps, log: false)
    assert error.reason == :version_collision
    assert Enum.sort(error.owners) == [:collide_a, :collide_b]
    assert error.version == @version

    message = Exception.message(error)
    assert message =~ "collide_a"
    assert message =~ "collide_b"
    assert message =~ Integer.to_string(@version)

    assert MigrationCase.schema_versions(repo) == []
    refute MigrationCase.table_exists?(repo, "fixture_collide_a_items")
    refute MigrationCase.table_exists?(repo, "fixture_collide_b_items")
  end
end
