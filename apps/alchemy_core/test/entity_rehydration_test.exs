defmodule AlchemyCore.EntityRehydrationTest do
  # S7: killing Contents restarts the subtree and reloads flushed child state.
  use ExUnit.Case, async: false

  alias Alchemy.Entity.Components
  alias AlchemyCore.ComponentFixtures.Health
  alias AlchemyCore.EntityHelpers, as: H
  alias AlchemyCore.EntitySupervisor
  alias AlchemyCore.FixtureEntities.RecordingEntity
  alias AlchemyCore.TestFixtures.EntityLifecycle, as: Types

  setup do
    H.setup_lifecycle!()
  end

  test "S7 killing Contents rehydrates children from the last flush", %{opts: opts} do
    assert {:ok, world_id} = H.spawn_registered(Types.container_key(), nil, %{}, opts)

    assert {:ok, first_id} =
             H.spawn_registered(Types.actor_key(), world_id, %{health: %{hp: 1}}, opts)

    assert {:ok, second_id} =
             H.spawn_registered(Types.actor_key(), world_id, %{health: %{hp: 2}}, opts)

    unrelated = H.unique_id(:sibling_root)

    H.attach!(unrelated, RecordingEntity, %{
      test_pid: self(),
      active: :atomics.new(1, []),
      max: :atomics.new(1, [])
    })

    unrelated_server = EntitySupervisor.whereis(unrelated)
    put!(first_id, Health, %{hp: 11})
    put!(second_id, Health, %{hp: 22})
    assert {:ok, _} = H.flush(EntitySupervisor.whereis(first_id))
    assert {:ok, _} = H.flush(EntitySupervisor.whereis(second_id))

    old_branches = [H.branch_pid(first_id), H.branch_pid(second_id)]
    refs = Enum.map(old_branches, &Process.monitor/1)
    world_branch = H.branch_pid(world_id)
    contents = H.contents_pid(world_branch)
    old_server = EntitySupervisor.whereis(world_id)
    baseline = H.service_pids()

    Process.exit(contents, :kill)

    for {ref, pid} <- Enum.zip(refs, old_branches) do
      assert_receive {:DOWN, ^ref, :process, ^pid, _reason}, 5_000
      refute Process.alive?(pid)
    end

    assert is_pid(H.await_new_server(world_id, old_server))
    assert H.branch_pid(world_id) == world_branch
    assert H.contents_pid(world_branch) != contents
    assert :ok = H.await_running(first_id)
    assert :ok = H.await_running(second_id)
    refute H.branch_pid(first_id) in old_branches
    refute H.branch_pid(second_id) in old_branches

    assert {:ok, listed} = EntitySupervisor.children(world_id)
    assert Enum.sort(listed) == Enum.sort([first_id, second_id])
    assert component_hp(first_id) == 11
    assert component_hp(second_id) == 22
    assert stored_hp(first_id) == 11
    assert stored_hp(second_id) == 22
    assert EntitySupervisor.whereis(unrelated) == unrelated_server
    assert H.service_pids() == baseline
  end

  defp put!(id, module, data) do
    assert {:ok, _event, _results} =
             AlchemyCore.EventBus.dispatch(H.event(id, :edit, %{put: module, data: data}))
  end

  defp component_hp(id), do: H.component_state(id)[:health][:hp]

  defp stored_hp(id) do
    Components.state(H.load_snapshot!(id, [Health]).components)[:health][:hp]
  end
end
