defmodule AlchemyWorld.HierarchyRejectionTest do
  use ExUnit.Case, async: false

  alias AlchemyWorld.TestHelpers, as: H

  setup do
    %{opts: H.setup!()}
  end

  test "S6 room cannot skip zone under an area", %{opts: opts} do
    {:ok, world} = H.spawn(:world, nil, H.payload("root"), opts)
    {:ok, area} = H.spawn(:area, world, H.payload("area"), opts)
    H.assert_invalid_parent(:room, area, :zone, :area, opts)
  end

  test "S7 zone cannot be parented by a room", %{opts: opts} do
    %{room: room} = H.chain(opts)
    H.assert_invalid_parent(:zone, room, :area, :room, opts)
  end

  test "S8 room cannot skip area and zone under a world", %{opts: opts} do
    {:ok, world} = H.spawn(:world, nil, H.payload("root"), opts)
    H.assert_invalid_parent(:room, world, :zone, :world, opts)
  end

  test "S9 world is root-only", %{opts: opts} do
    {:ok, world} = H.spawn(:world, nil, H.payload("root"), opts)
    H.assert_invalid_parent(:world, world, nil, :world, opts)
  end

  test "S6-S9 absent and malformed parent ids return missing without writes", %{opts: opts} do
    H.assert_invalid_parent(:area, nil, :world, :missing, opts)
    H.assert_invalid_parent(:area, "not-a-uuid", :world, :missing, opts)
    H.assert_invalid_parent(:area, AlchemyCore.Entity.Id.generate(), :world, :missing, opts)
  end

  test "S6-S9 persisted foreign owner is rejected before attach", %{opts: opts} do
    {:ok, foreign} =
      AlchemyCore.Entity.Store.insert(Alchemy.Repo, %{
        type: "fixture",
        owner_plugin: "fixture_plugin",
        parent_id: nil
      })

    H.assert_invalid_parent(:area, foreign.id, :world, {"fixture_plugin", "fixture"}, opts)
  end
end
