defmodule AlchemyCore.EntityContainerTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureLog

  alias AlchemyCore.EntityHelpers, as: H
  alias AlchemyCore.EntitySupervisor, as: ES
  alias AlchemyCore.Entity.{Contents, Server}

  alias AlchemyCore.FixtureEntities.{
    ContainerEntity,
    CrashingEntity,
    FixtureChild,
    InvalidContainerEntity,
    RecordingEntity
  }

  test "S1 plain attachments remain at the root and restart their whole subtree" do
    id = H.unique_id(:root)
    baseline = H.service_pids()
    branch = H.attach!(id, CrashingEntity, %{test_pid: self()})
    assert_receive {:child_started, helper}, 5_000
    server = apply(ES, :whereis, [id])
    assert H.child_pid(branch, FixtureChild) == helper
    assert branch in root_branches()
    refute Contents in Keyword.keys(H.branch_children(branch))

    capture_log(fn ->
      assert {:error, :entity_restarting} =
               AlchemyCore.EventBus.dispatch(H.event(id, :crash, %{crash: :boom}))
    end)

    assert_receive {:child_started, replacement}, 5_000
    next_server = H.await_new_server(id, server)
    assert replacement != helper
    assert H.child_pid(branch, FixtureChild) == replacement
    assert H.child_pid(branch, Server) == next_server
    assert branch in root_branches()
    assert H.service_pids() == baseline
  end

  test "S2 a parented attachment belongs to Contents and both listing APIs agree" do
    container_id = H.unique_id(:container)
    child_id = H.unique_id(:child)
    container = H.attach!(container_id, ContainerEntity, %{test_pid: self()})
    assert_receive {:child_started, _helper}, 5_000
    contents = H.contents_pid(container)
    child = H.attach!(child_id, RecordingEntity, recording_data(), parent: container_id)
    assert {child_id, child} in H.contents_children(contents)
    refute child in root_branches()
    assert is_pid(apply(ES, :whereis, [child_id]))
    assert {:ok, [child_id]} == apply(ES, :children, [container_id])

    assert apply(Server, :children, [apply(ES, :whereis, [container_id])]) ==
             apply(ES, :children, [container_id])
  end

  test "S3 an unknown parent rejects attach before any Branch starts" do
    id = H.unique_id(:attempt)
    parent_id = H.unique_id(:unknown)
    cleanup(id)
    count = DynamicSupervisor.count_children(ES)

    assert {:error, {:parent_not_found, ^parent_id}} =
             apply(ES, :attach, [id, RecordingEntity, recording_data(), [parent: parent_id]])

    assert apply(ES, :status, [id]) == :not_found
    assert DynamicSupervisor.count_children(ES) == count
  end

  test "S4 a live non-container rejects attach and remains unchanged" do
    parent_id = H.unique_id(:plain)
    id = H.unique_id(:attempt)
    cleanup(id)
    parent = H.attach!(parent_id, RecordingEntity, recording_data())
    server = apply(ES, :whereis, [parent_id])
    before_children = H.branch_children(parent)
    count = DynamicSupervisor.count_children(ES)

    assert {:error, {:parent_not_container, ^parent_id}} =
             apply(ES, :attach, [id, RecordingEntity, recording_data(), [parent: parent_id]])

    assert apply(ES, :status, [id]) == :not_found
    assert H.branch_children(parent) == before_children
    assert apply(ES, :whereis, [parent_id]) == server
    assert DynamicSupervisor.count_children(ES) == count
  end

  test "S4 invalid container options and callbacks reject without starting anything" do
    count = DynamicSupervisor.count_children(ES)

    for {module, opts, value} <- [
          {RecordingEntity, [container: :invalid], :invalid},
          {InvalidContainerEntity, [], :invalid}
        ] do
      id = H.unique_id(:invalid_container)
      cleanup(id)

      assert {:error, {:invalid_option, {:container, ^value}}} =
               apply(ES, :attach, [id, module, recording_data(), opts])

      assert apply(ES, :status, [id]) == :not_found
      assert DynamicSupervisor.count_children(ES) == count
    end
  end

  test "S5 a child Server crash preserves its Branch, container, and sibling" do
    {container_id, container, contents} = attach_container()
    first_id = H.unique_id(:first)
    second_id = H.unique_id(:second)
    first = H.attach!(first_id, CrashingEntity, %{test_pid: self()}, parent: container_id)
    assert_receive {:child_started, _first_helper}, 5_000
    second = H.attach!(second_id, RecordingEntity, recording_data(), parent: container_id)
    first_server = apply(ES, :whereis, [first_id])
    second_server = apply(ES, :whereis, [second_id])
    container_server = apply(ES, :whereis, [container_id])
    assert {first_id, first} in H.contents_children(contents)
    assert {second_id, second} in H.contents_children(contents)

    capture_log(fn ->
      assert {:error, :entity_restarting} =
               AlchemyCore.EventBus.dispatch(H.event(first_id, :crash, %{crash: :child_boom}))
    end)

    replacement = H.await_new_server(first_id, first_server)
    assert H.child_pid(first, Server) == replacement
    assert {first_id, first} in H.contents_children(contents)
    assert H.contents_pid(container) == contents
    assert apply(ES, :whereis, [container_id]) == container_server
    assert apply(ES, :whereis, [second_id]) == second_server
    assert {second_id, second} in H.contents_children(contents)
  end

  test "S6 a container Server crash leaves helper, Contents, and children alive" do
    {container_id, container, contents} = attach_container()
    helper = H.child_pid(container, FixtureChild)
    ids = for _ <- 1..2, do: H.unique_id(:child)

    branches =
      for id <- ids, do: H.attach!(id, RecordingEntity, recording_data(), parent: container_id)

    servers = Enum.map(ids, &apply(ES, :whereis, [&1]))
    old_server = apply(ES, :whereis, [container_id])
    assert length(H.contents_children(contents)) == 2

    capture_log(fn ->
      assert {:error, :entity_restarting} =
               AlchemyCore.EventBus.dispatch(
                 H.event(container_id, :crash, %{crash: :container_boom})
               )
    end)

    assert is_pid(H.await_new_server(container_id, old_server))
    assert H.child_pid(container, FixtureChild) == helper
    assert H.contents_pid(container) == contents
    assert Enum.map(ids, &apply(ES, :whereis, [&1])) == servers
    assert Enum.map(H.contents_children(contents), &elem(&1, 1)) == branches
  end

  test "S7 child give-up removes it and delivers the final cause to the container" do
    {container_id, container, contents} = attach_container()
    child_id = H.unique_id(:failing)
    sibling_id = H.unique_id(:sibling)

    failing =
      H.attach!(child_id, CrashingEntity, %{test_pid: self()},
        parent: container_id,
        max_restarts: 1
      )

    assert_receive {:child_started, first_helper}, 5_000
    sibling = H.attach!(sibling_id, RecordingEntity, recording_data(), parent: container_id)
    container_server = apply(ES, :whereis, [container_id])
    sibling_server = apply(ES, :whereis, [sibling_id])
    monitor = Process.monitor(failing)
    send(first_helper, {:exit, :first_failure})
    assert_receive {:child_started, second_helper}, 5_000
    H.await_running(child_id)
    assert {child_id, failing} in H.contents_children(contents)
    send(second_helper, {:exit, :final_failure})

    assert_receive {:DOWN, ^monitor, :process, ^failing,
                    {:shutdown, {:max_restarts, :final_failure}}},
                   5_000

    assert_receive {:child_failed,
                    %Alchemy.Event{
                      type: :child_failed,
                      schema_version: 1,
                      source: {:system, :entity_supervision},
                      target: {:entity, ^container_id},
                      payload: %{child_id: ^child_id, reason: :final_failure}
                    }},
                   5_000

    assert apply(ES, :children, [container_id]) == {:ok, [sibling_id]}
    assert apply(ES, :status, [child_id]) == :not_found
    assert H.contents_pid(container) == contents
    assert apply(ES, :whereis, [container_id]) == container_server
    assert {sibling_id, sibling} in H.contents_children(contents)
    assert apply(ES, :whereis, [sibling_id]) == sibling_server
  end

  test "S8 child restart and give-up telemetry carry their own final reasons" do
    {container_id, _container, contents} = attach_container()
    child_id = H.unique_id(:telemetry_child)
    H.attach_child_telemetry(self(), child_id)

    branch =
      H.attach!(child_id, CrashingEntity, %{test_pid: self()},
        parent: container_id,
        max_restarts: 1
      )

    assert_receive {:child_started, first_helper}, 5_000
    monitor = Process.monitor(branch)
    send(first_helper, {:exit, :first_failure})

    assert_receive {:entity_telemetry, [:alchemy, :entity, :child, :restarted], %{count: 1},
                    %{entity_id: ^child_id, container_id: ^container_id, reason: :first_failure}},
                   5_000

    assert_receive {:child_started, second_helper}, 5_000
    H.await_running(child_id)
    assert {child_id, branch} in H.contents_children(contents)
    send(second_helper, {:exit, :final_failure})

    assert_receive {:entity_telemetry, [:alchemy, :entity, :child, :gave_up], %{count: 1},
                    %{entity_id: ^child_id, container_id: ^container_id, reason: :final_failure}},
                   5_000

    assert_receive {:DOWN, ^monitor, :process, ^branch, _}, 5_000
    assert apply(ES, :status, [child_id]) == :not_found
  end

  test "S9 Contents death replaces its suffix and does not rehydrate children" do
    {container_id, container, contents} = attach_container()
    helper = H.child_pid(container, FixtureChild)
    unrelated_id = H.unique_id(:unrelated)
    unrelated = H.attach!(unrelated_id, RecordingEntity, recording_data())
    unrelated_server = apply(ES, :whereis, [unrelated_id])
    ids = for _ <- 1..2, do: H.unique_id(:old_child)

    branches =
      for id <- ids, do: H.attach!(id, RecordingEntity, recording_data(), parent: container_id)

    refs = Enum.map(branches, &Process.monitor/1)
    old_server = apply(ES, :whereis, [container_id])
    baseline = H.service_pids()
    assert length(H.contents_children(contents)) == 2

    capture_log(fn ->
      Process.exit(contents, :kill)

      for {ref, pid} <- Enum.zip(refs, branches) do
        assert_receive {:DOWN, ^ref, :process, ^pid, _}, 5_000
      end

      assert is_pid(H.await_new_server(container_id, old_server))
    end)

    assert H.contents_pid(container) != contents
    assert H.child_pid(container, FixtureChild) == helper
    assert apply(ES, :children, [container_id]) == {:ok, []}
    for id <- ids, do: assert(apply(ES, :status, [id]) == :not_found)
    assert apply(ES, :whereis, [unrelated_id]) == unrelated_server
    assert Process.alive?(unrelated)
    assert H.service_pids() == baseline
  end

  test "S10 four levels have exact Branch parentage and independent addresses" do
    world_id = H.unique_id(:world)
    area_id = H.unique_id(:area)
    room_id = H.unique_id(:room)
    item_id = H.unique_id(:item)
    world = H.attach!(world_id, ContainerEntity, %{test_pid: self()})
    assert_receive {:child_started, _}, 5_000
    area = H.attach!(area_id, ContainerEntity, %{test_pid: self()}, parent: world_id)
    assert_receive {:child_started, _}, 5_000
    room = H.attach!(room_id, ContainerEntity, %{test_pid: self()}, parent: area_id)
    assert_receive {:child_started, _}, 5_000
    item = H.attach!(item_id, RecordingEntity, recording_data(), parent: room_id)

    for {parent_id, parent, child_id, child} <- [
          {world_id, world, area_id, area},
          {area_id, area, room_id, room},
          {room_id, room, item_id, item}
        ] do
      contents = H.contents_pid(parent)
      assert {child_id, child} in H.contents_children(contents)
      assert apply(ES, :children, [parent_id]) == {:ok, [child_id]}
      assert is_pid(apply(ES, :whereis, [parent_id]))
      assert is_pid(apply(ES, :whereis, [child_id]))
    end

    assert world in root_branches()
    for branch <- [area, room, item], do: refute(branch in root_branches())
  end

  defp attach_container do
    id = H.unique_id(:container)
    branch = H.attach!(id, ContainerEntity, %{test_pid: self()})
    assert_receive {:child_started, _helper}, 5_000
    {id, branch, H.contents_pid(branch)}
  end

  defp recording_data do
    %{test_pid: self(), active: :atomics.new(1, []), max: :atomics.new(1, [])}
  end

  defp root_branches do
    for {_id, pid, _type, _modules} <- DynamicSupervisor.which_children(ES), do: pid
  end

  defp cleanup(id) do
    on_exit(fn ->
      if apply(ES, :status, [id]) != :not_found, do: apply(ES, :detach, [id])
    end)
  end
end
