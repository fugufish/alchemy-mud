defmodule AlchemyCore.EntityComponentsTest do
  # S4–S5: in-memory component writes. The module is resolved at runtime.
  use ExUnit.Case, async: true

  alias AlchemyCore.ComponentFixtures.{Focus, Health}

  test "S4 a rejected cast leaves state and the dirty set unchanged" do
    components = components!()

    assert {:ok, state} = components.put(components.new(), Health, %{hp: 10})
    snapshot_state = components.state(state)
    snapshot_dirty = components.dirty(state)
    assert snapshot_state == %{health: %{hp: 10}}
    assert snapshot_dirty == MapSet.new([:health])

    assert {:error, :missing_hp} = components.put(state, Health, %{})
    assert components.state(state) == snapshot_state
    assert components.dirty(state) == snapshot_dirty
  end

  test "S5 put, update, put, and delete keep both keys dirty" do
    components = components!()

    assert {:ok, state} = components.put(components.new(), Health, %{hp: 10})
    assert components.state(state) == %{health: %{hp: 10}}
    assert components.dirty(state) == MapSet.new([:health])

    assert {:ok, state} = components.update(state, Health, fn %{hp: hp} -> %{hp: hp - 1} end)
    assert components.state(state) == %{health: %{hp: 9}}
    assert components.dirty(state) == MapSet.new([:health])

    assert {:ok, state} = components.put(state, Focus, %{points: 1})
    assert components.state(state) == %{health: %{hp: 9}, focus: %{points: 1}}
    assert components.dirty(state) == MapSet.new([:health, :focus])

    assert {:ok, state} = components.delete(state, Health)
    assert components.state(state) == %{focus: %{points: 1}}
    assert components.dirty(state) == MapSet.new([:health, :focus])
  end

  defp components! do
    assert_loaded!(Module.concat(["Alchemy", "Entity", "Components"]))
  end

  defp assert_loaded!(module) do
    assert Code.ensure_loaded?(module),
           "expected #{inspect(module)} to be compiled and loadable"

    module
  end
end
