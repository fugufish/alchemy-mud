defmodule AlchemyCore.MigratorOrderTest do
  # S1: core runs first, then mig_a, then mig_b, for either configured order.
  # mig_b's version is lower than mig_a's, and both are lower than core's
  # baseline, so a version-only sort would run B, then A, then core.
  use ExUnit.Case, async: false

  alias AlchemyCore.MigrationCase
  alias AlchemyCore.TestFixtures

  @core_baseline 20_261_204_000_000
  @mig_a 20_000_102_000_000
  @mig_b 20_000_101_000_000

  test "runs core, then A, then B regardless of configured order" do
    TestFixtures.load([:mig_a, :mig_b])

    for order <- [[:mig_b, :mig_a], [:mig_a, :mig_b]] do
      repo = MigrationCase.start_scratch_repo!()

      try do
        migrator = MigrationCase.migrator!()
        apps = Enum.map(order, &TestFixtures.app/1)

        assert {:ok, ran} = migrator.up(repo, apps, log: false)

        {core, plugins} =
          ran
          |> Enum.map(&{&1.owner, &1.version})
          |> Enum.split_while(fn {owner, _version} -> owner == :alchemy_core end)

        assert [{:alchemy_core, @core_baseline} | _] = core
        assert Enum.map(core, &elem(&1, 1)) == Enum.sort(Enum.map(core, &elem(&1, 1)))
        assert plugins == [{:mig_a, @mig_a}, {:mig_b, @mig_b}]

        versions = MigrationCase.schema_versions(repo)
        assert @core_baseline in versions
        assert @mig_a in versions
        assert @mig_b in versions
      after
        ExUnit.Callbacks.stop_supervised(AlchemyCore.TestScratchRepo)
      end
    end
  end
end
