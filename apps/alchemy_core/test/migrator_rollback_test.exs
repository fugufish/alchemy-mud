defmodule AlchemyCore.MigratorRollbackTest do
  # S6: one rollback step reverts the highest version, which belongs to rb_a
  # even though rb_a runs before rb_b.
  use ExUnit.Case, async: false

  alias AlchemyCore.MigrationCase
  alias AlchemyCore.TestFixtures

  @core_baseline 20_261_204_000_000
  @rb_a 20_990_102_000_000
  @rb_b 20_990_101_000_000
  @repo_arg "AlchemyCore.TestScratchRepo"

  setup do
    previous = Application.get_env(:alchemy_runtime, :plugins, [])

    on_exit(fn ->
      Application.put_env(:alchemy_runtime, :plugins, previous)
    end)

    Application.put_env(:alchemy_runtime, :plugins, [
      TestFixtures.app(:rb_a),
      TestFixtures.app(:rb_b)
    ])

    TestFixtures.load([:rb_a, :rb_b])
    %{repo: MigrationCase.start_scratch_repo!()}
  end

  test "rolls back only the newest version and reports it down", %{repo: repo} do
    Mix.Task.rerun("alchemy.migrate", ["--repo", @repo_arg, "--quiet"])

    before = MigrationCase.schema_versions(repo)
    assert Enum.max(before) == @rb_a

    Mix.Task.rerun("alchemy.rollback", ["--repo", @repo_arg, "--step", "1", "--quiet"])

    remaining = MigrationCase.schema_versions(repo)
    assert Enum.sort(remaining) == Enum.sort(before -- [@rb_a])
    assert @core_baseline in remaining
    assert @rb_b in remaining
    refute @rb_a in remaining
    refute MigrationCase.table_exists?(repo, "fixture_rb_a_items")
    assert MigrationCase.table_exists?(repo, "fixture_rb_b_items")

    output =
      ExUnit.CaptureIO.capture_io(fn ->
        Mix.Task.rerun("alchemy.migrations", ["--repo", @repo_arg])
      end)

    line =
      output |> String.split("\n") |> Enum.find(&String.contains?(&1, Integer.to_string(@rb_a)))

    assert line =~ "down"
    assert line =~ "rb_a"
  end
end
