defmodule AlchemyCore.MigratorUnlistedTest do
  # S2: a loaded but unconfigured plugin's migrations are not collected or applied.
  use ExUnit.Case, async: false

  alias AlchemyCore.MigrationCase
  alias AlchemyCore.TestFixtures

  @mig_c 20_000_103_000_000

  setup do
    TestFixtures.load([:mig_a, :mig_c])
    %{repo: MigrationCase.start_scratch_repo!()}
  end

  test "does not collect or apply mig_c when only mig_a is configured", %{repo: repo} do
    migrator = MigrationCase.migrator!()
    apps = [TestFixtures.app(:mig_a)]

    assert {:ok, sources} = migrator.sources(apps)
    assert Enum.any?(sources, &(&1.owner == :mig_a))

    refute Enum.any?(sources, fn source ->
             source.owner == :mig_c or String.contains?(source.path, "/mig_c")
           end)

    assert {:ok, _} = migrator.up(repo, apps, log: false)

    refute @mig_c in MigrationCase.schema_versions(repo)
    refute MigrationCase.table_exists?(repo, "fixture_mig_c_items")
  end
end
