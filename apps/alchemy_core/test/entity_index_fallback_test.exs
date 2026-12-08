defmodule AlchemyCore.EntityIndexFallbackTest do
  use ExUnit.Case, async: false

  alias Alchemy.Entity.Components
  alias AlchemyCore.ComponentFixtures.Health
  alias AlchemyCore.Entity.Store

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Alchemy.Repo)
    :ok
  end

  test "S7 explicit fallback sees saved unloaded components while the live index does not" do
    repo = Alchemy.Repo
    assert {:ok, parent} = Store.insert(repo, %{type: "fixture"})
    assert {:ok, child} = Store.insert(repo, %{type: "fixture", parent_id: parent.id})
    assert {:ok, components} = Components.put(child.components, Health, %{hp: 10})
    assert {:ok, _saved} = Store.save(repo, %{child | components: components})

    query = AlchemyCore.Entity.Store.Query
    assert {:ok, [child.id]} == apply(query, :with_component, [repo, :health])
    assert {:ok, [child.id]} == apply(query, :with_components, [repo, [:health]])
    assert {:ok, [child.id]} == apply(query, :children_of, [repo, parent.id])
    refute child.id in apply(AlchemyCore.Entity.Index, :with_component, [:health])
  end
end
