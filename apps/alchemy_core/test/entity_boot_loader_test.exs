defmodule AlchemyCore.EntityBootLoaderTest do
  # S6: boot attaches world → area → room → item under each container after ready.
  use ExUnit.Case, async: false

  alias AlchemyCore.EntityHelpers, as: H
  alias AlchemyCore.EntitySupervisor

  setup do
    H.setup_lifecycle!()
  end

  test "S6 boot attaches a world chain under each container after it is ready", %{opts: opts} do
    world = H.stored_entity!(:probe_container, nil)
    area = H.stored_entity!(:probe_container, world.id)
    room = H.stored_entity!(:probe_container, area.id)
    item = H.stored_entity!(:probe_item, room.id)

    for id <- [item.id, room.id, area.id, world.id], do: H.detach_later(id)

    # BootLoader.load is the only trigger. Each ready container must start the
    # next level itself; this test does not call Loader.trigger.
    assert {:ok, _branch} = H.boot_load(world.id, opts)

    for id <- [world.id, area.id, room.id, item.id] do
      assert :ok = H.await_running(id)
    end

    probes = await_probes([world.id, area.id, room.id, item.id])
    assert probes[world.id] == nil
    assert probes[area.id] == world.id
    assert probes[room.id] == area.id
    assert probes[item.id] == room.id

    assert EntitySupervisor.children(world.id) == {:ok, [area.id]}
    assert EntitySupervisor.children(area.id) == {:ok, [room.id]}
    assert EntitySupervisor.children(room.id) == {:ok, [item.id]}

    for id <- [world.id, area.id, room.id, item.id] do
      pid = EntitySupervisor.whereis(id)
      assert is_pid(pid)
      assert [{^pid, _}] = Registry.lookup(AlchemyCore.Registry, {AlchemyCore.Entity, id})
    end

    roots = H.root_branch_pids()
    assert H.branch_pid(world.id) in roots
    refute H.branch_pid(area.id) in roots
    refute H.branch_pid(room.id) in roots
    refute H.branch_pid(item.id) in roots
  end

  defp await_probes(ids) do
    await_probes(MapSet.new(ids), %{}, System.monotonic_time(:millisecond) + 5_000)
  end

  defp await_probes(remaining, acc, deadline) do
    if MapSet.size(remaining) == 0 do
      acc
    else
      timeout = max(deadline - System.monotonic_time(:millisecond), 0)

      receive do
        {:ready_probe, id, parent, ready} ->
          if MapSet.member?(remaining, id) do
            assert ready, "child #{id} attached before parent #{inspect(parent)} was ready"

            await_probes(MapSet.delete(remaining, id), Map.put(acc, id, parent), deadline)
          else
            await_probes(remaining, acc, deadline)
          end
      after
        timeout ->
          flunk(
            "timed out waiting for ready probes, missing #{inspect(MapSet.to_list(remaining))}"
          )
      end
    end
  end
end
