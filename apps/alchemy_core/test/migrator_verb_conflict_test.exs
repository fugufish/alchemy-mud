defmodule AlchemyCore.MigratorVerbConflictTest do
  use ExUnit.Case
  alias AlchemyCore.TestFixtures

  test "S3 migration sources still resolve for conflicting command verbs" do
    TestFixtures.load([:cmd_a, :cmd_b])
    apps = Enum.map([:cmd_a, :cmd_b], &TestFixtures.app/1)
    assert {:ok, sources} = apply(AlchemyCore.Migrator, :sources, [apps])
    assert Enum.any?(sources, &(&1.owner == :alchemy_core))

    assert {:error, %{reason: {:verb_conflict, "look", _}}} =
             apply(AlchemyCore.CommandVerbTable, :build, [
               [
                 TestFixtures.command_descriptor(:cmd_a, :look, ["look"]),
                 TestFixtures.command_descriptor(:cmd_b, :inspect, ["look"])
               ],
               %{}
             ])
  end
end
