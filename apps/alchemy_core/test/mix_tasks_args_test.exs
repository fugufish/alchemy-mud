defmodule AlchemyCore.MixTasksArgsTest do
  # Stray positionals and an unloadable --repo must be Mix.Error, not a crash.
  use ExUnit.Case, async: false

  @tasks ~w(alchemy.migrate alchemy.rollback alchemy.migrations)

  test "rejects stray positional arguments" do
    for task <- @tasks do
      assert_raise Mix.Error, ~r/unexpected arguments: nope/, fn ->
        Mix.Task.rerun(task, ["nope"])
      end
    end
  end

  test "rejects a repo module that cannot be loaded" do
    for task <- @tasks do
      assert_raise Mix.Error, ~r/could not load NotAReal\.Repo/, fn ->
        Mix.Task.rerun(task, ["--repo", "NotAReal.Repo", "--quiet"])
      end
    end
  end
end
