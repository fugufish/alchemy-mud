defmodule AlchemyCalendar.RevisionLockTest do
  use ExUnit.Case, async: false

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Alchemy.Repo)
  end

  defp calendar(fun, args), do: apply(Module.concat(["AlchemyCalendar"]), fun, args)

  defp convert(revision, instant),
    do: apply(Module.concat(["AlchemyCalendar", "Conversion"]), :convert, [revision, instant])

  test "rejects an in-place edit of a revision simulated as used" do
    assert {:ok, revision} =
             calendar(:create_revision, ["w-lock", CalendarFixtures.valid_attrs()])

    original_updated_at = revision.updated_at
    assert {:ok, used} = calendar(:mark_used, [revision])
    assert %DateTime{} = used.used_at
    assert used.updated_at == original_updated_at

    for source <- [used, revision] do
      assert {:ok, again} = calendar(:mark_used, [source])
      assert again.used_at == used.used_at
      assert again.updated_at == original_updated_at
    end

    assert {:error, :revision_in_use} = calendar(:update_revision, [used, %{hours_per_day: 5}])

    assert {:error, :revision_in_use} =
             calendar(:update_revision, [revision, %{hours_per_day: 5}])

    stored = calendar(:get_revision, ["w-lock", 1])
    assert stored.hours_per_day == 4
    assert stored.updated_at == original_updated_at

    assert {:ok, unused} =
             calendar(:create_revision, ["w-unused", CalendarFixtures.valid_attrs()])

    assert {:ok, updated} = calendar(:update_revision, [unused, %{hours_per_day: 5}])
    assert updated.id == unused.id
    assert updated.hours_per_day == 5

    Alchemy.Repo.query!("DELETE FROM calendar_revisions WHERE id = $1", [unused.id])
    assert {:error, :not_found} = calendar(:mark_used, [unused])
  end

  test "changeset reports a used revision while update_revision stays an atom error" do
    assert {:ok, revision} =
             calendar(:create_revision, ["w-changeset-lock", CalendarFixtures.valid_attrs()])

    assert {:ok, used} = calendar(:mark_used, [revision])
    changeset = calendar(:changeset, [used, %{hours_per_day: 5}])
    errors = CalendarFixtures.errors_on(changeset)

    assert Enum.any?(errors.used_at, fn {message, _opts} -> message == "revision is in use" end)

    assert {:error, :revision_in_use} =
             calendar(:update_revision, [used, %{hours_per_day: 5}])
  end

  test "returns not_found when updating a definition that has no id" do
    definition = struct(Module.concat(["AlchemyCalendar", "Definition"]))
    assert {:error, :not_found} = calendar(:update_revision, [definition, %{hours_per_day: 5}])
  end

  test "creates a new revision without changing historical conversion under a prior revision simulated as used" do
    assert {:ok, first} =
             calendar(:create_revision, ["w-history", CalendarFixtures.valid_attrs()])

    instants = [0, 98, 359]
    before = Enum.map(instants, &convert(first, &1))
    assert Enum.all?(before, &match?({:ok, _}, &1))
    assert {:ok, used} = calendar(:mark_used, [first])

    attrs = %{CalendarFixtures.valid_attrs() | hours_per_day: 5}
    assert {:ok, second} = calendar(:create_revision, ["w-history", attrs])
    assert second.revision == 2
    reloaded = calendar(:get_revision, ["w-history", 1])
    assert reloaded.id == first.id
    assert reloaded.hours_per_day == 4
    assert reloaded.used_at == used.used_at
    assert reloaded.updated_at == first.updated_at
    assert Enum.map(instants, &convert(reloaded, &1)) == before

    assert Enum.any?(Enum.zip(instants, before), fn {instant, old} ->
             {:ok, old_moment} = old
             {:ok, new_moment} = convert(second, instant)
             Map.drop(new_moment, [:revision]) != Map.drop(old_moment, [:revision])
           end)
  end
end
