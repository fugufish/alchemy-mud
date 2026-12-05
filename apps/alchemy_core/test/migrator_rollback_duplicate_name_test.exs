defmodule AlchemyCore.MigratorRollbackDuplicateNameTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.MigrationCase
  alias AlchemyCore.Migrator
  alias AlchemyCore.TestFixtures

  @first 20_990_201_000_000
  @second 20_990_301_000_000

  setup do
    TestFixtures.load([:same_name_a, :same_name_b])
    %{repo: MigrationCase.start_scratch_repo!()}
  end

  test "rollback of two versions accepts the same migration name in separate sources", %{
    repo: repo
  } do
    apps = [TestFixtures.app(:same_name_a), TestFixtures.app(:same_name_b)]
    assert {:ok, _} = Migrator.up(repo, apps, log: false)

    assert MigrationCase.table_exists?(repo, "fixture_same_name_a_items")
    assert MigrationCase.table_exists?(repo, "fixture_same_name_b_items")

    assert {:ok, reverted} =
             Migrator.rollback(repo, apps,
               step: 2,
               all: true,
               to: 1,
               to_exclusive: 0,
               log: false
             )

    assert Enum.map(reverted, &{&1.owner, &1.version}) == [
             {:same_name_b, @second},
             {:same_name_a, @first}
           ]

    refute MigrationCase.table_exists?(repo, "fixture_same_name_a_items")
    refute MigrationCase.table_exists?(repo, "fixture_same_name_b_items")
    refute @first in MigrationCase.schema_versions(repo)
    refute @second in MigrationCase.schema_versions(repo)
  end

  test "rejects an invalid rollback step", %{repo: repo} do
    apps = [TestFixtures.app(:same_name_a), TestFixtures.app(:same_name_b)]

    for step <- [-1, 1.5, "2"] do
      assert {:error, error} = Migrator.rollback(repo, apps, step: step)
      assert error.reason == {:invalid_step, step}
      assert Exception.message(error) =~ "non-negative integer"
    end

    assert MigrationCase.schema_versions(repo) == []
  end
end
