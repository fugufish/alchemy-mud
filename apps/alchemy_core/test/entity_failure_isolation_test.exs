defmodule AlchemyCore.EntityFailureIsolationTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EntityHelpers, as: H
  alias AlchemyCore.FixtureEntities.{CrashingEntity, FixtureChild, RecordingEntity, RespecEntity}

  test "S2 server and child failures restart only their entity subtree" do
    id = H.unique_id(:failure)
    other_id = H.unique_id(:unrelated)
    H.attach_telemetry(self(), id)
    baseline = H.service_pids()
    other_branch = H.attach!(other_id, RecordingEntity, recording_data())
    other_server = apply(AlchemyCore.EntitySupervisor, :whereis, [other_id])
    branch = H.attach!(id, CrashingEntity, %{test_pid: self()})
    assert_receive {:child_started, child_1}, 5_000
    server_1 = apply(AlchemyCore.EntitySupervisor, :whereis, [id])
    assert H.child_pid(branch, FixtureChild) == child_1

    assert {:error, :entity_restarting} =
             AlchemyCore.EventBus.dispatch(H.event(id, :crash, %{crash: :fixture_crash}))

    assert {%{count: 1}, first} = H.await_failure(id)

    assert %{
             entity_id: ^id,
             incarnation: 1,
             restart_count: 1,
             action: :restart,
             failed_child: AlchemyCore.Entity.Server,
             subtree: [FixtureChild, AlchemyCore.Entity.Server]
           } = first

    assert first.module == CrashingEntity
    assert {%RuntimeError{message: message}, _stacktrace} = first.reason
    assert message =~ "fixture_crash"
    assert_receive {:child_started, child_2}, 5_000
    H.await_running(id)
    server_2 = apply(AlchemyCore.EntitySupervisor, :whereis, [id])
    assert child_2 != child_1 and server_2 != server_1
    assert H.child_pid(branch, FixtureChild) == child_2
    assert_stable(baseline, other_branch, other_server, other_id, id, branch)

    send(child_2, {:exit, :child_boom})
    assert {%{count: 1}, second} = H.await_failure(id)

    assert %{
             incarnation: 2,
             restart_count: 2,
             failed_child: FixtureChild,
             reason: :child_boom,
             action: :restart
           } = second

    refute_receive {:entity_telemetry, [:alchemy, :entity, :failed], _, %{incarnation: 2}}, 50
    assert_receive {:child_started, child_3}, 5_000
    H.await_running(id)
    send(child_3, {:exit, :normal})
    assert {%{count: 1}, third} = H.await_failure(id)

    assert %{
             incarnation: 3,
             restart_count: 3,
             failed_child: FixtureChild,
             reason: :normal,
             action: :restart
           } = third

    refute_receive {:entity_telemetry, [:alchemy, :entity, :failed], _, %{incarnation: 3}}, 50
    assert_receive {:child_started, _child_4}, 5_000
    H.await_running(id)
    assert_stable(baseline, other_branch, other_server, other_id, id, branch)
  end

  test "S2 restart intensity gives up without restarting core services" do
    id = H.unique_id(:give_up)
    H.attach_telemetry(self(), id)
    baseline = H.service_pids()
    branch = H.attach!(id, CrashingEntity, %{test_pid: self()}, max_restarts: 2)
    monitor = Process.monitor(branch)
    assert_receive {:child_started, child_1}, 5_000

    for {child, incarnation, action} <- [
          {child_1, 1, :restart},
          {:next, 2, :restart},
          {:next, 3, :give_up}
        ] do
      actual_child =
        if child == :next do
          assert_receive {:child_started, pid}, 5_000
          H.await_running(id)
          pid
        else
          child
        end

      send(actual_child, {:exit, :child_boom})
      assert {%{count: 1}, metadata} = H.await_failure(id)

      assert %{
               incarnation: ^incarnation,
               restart_count: ^incarnation,
               action: ^action,
               failed_child: FixtureChild,
               reason: :child_boom
             } = metadata
    end

    assert_receive {:DOWN, ^monitor, :process, ^branch, _reason}, 5_000
    assert apply(AlchemyCore.EntitySupervisor, :status, [id]) == :not_found
    assert H.service_pids() == baseline
  end

  test "S2 detach shuts down a subtree without failure telemetry" do
    id = H.unique_id(:detach)
    H.attach_telemetry(self(), id)
    branch = H.attach!(id, CrashingEntity, %{test_pid: self()})
    assert_receive {:child_started, child}, 5_000
    server = apply(AlchemyCore.EntitySupervisor, :whereis, [id])
    monitors = Enum.map([branch, child, server], &Process.monitor/1)

    assert :ok = apply(AlchemyCore.EntitySupervisor, :detach, [id])

    for {ref, pid} <- Enum.zip(monitors, [branch, child, server]) do
      assert_receive {:DOWN, ^ref, :process, ^pid, _reason}, 5_000
    end

    assert apply(AlchemyCore.EntitySupervisor, :status, [id]) == :not_found
    refute_receive {:entity_telemetry, [:alchemy, :entity, :failed], _, %{entity_id: ^id}}, 50
  end

  test "S2 child_specs/1 runs again with the original attach_data on every restart" do
    id = H.unique_id(:respec)
    H.attach_telemetry(self(), id)
    data = %{test_pid: self(), calls: :counters.new(1, [])}
    branch = H.attach!(id, RespecEntity, data)
    assert_receive {:child_specs, 1, ^branch}, 5_000
    assert_receive {:child_started, child_1}, 5_000

    send(child_1, {:exit, :child_boom})
    assert {%{count: 1}, %{incarnation: 1, action: :restart}} = H.await_failure(id)
    assert_receive {:child_specs, 2, ^branch}, 5_000
    assert_receive {:child_started, child_2}, 5_000
    H.await_running(id)
    assert child_2 != child_1
    assert H.child_pid(branch, FixtureChild) == child_2
  end

  test "S2 a child_specs/1 failure on restart is a counted failure, not a branch crash" do
    id = H.unique_id(:respec_raise)
    H.attach_telemetry(self(), id)
    baseline = H.service_pids()
    data = %{test_pid: self(), calls: :counters.new(1, []), raise_from: 2}
    branch = H.attach!(id, RespecEntity, data, max_restarts: 1)
    monitor = Process.monitor(branch)
    assert_receive {:child_started, child}, 5_000

    send(child, {:exit, :child_boom})
    assert {_, %{incarnation: 1, restart_count: 1, action: :restart}} = H.await_failure(id)
    assert_receive {:child_specs, 2, ^branch}, 5_000
    assert {%{count: 1}, second} = H.await_failure(id)

    assert %{
             incarnation: 2,
             restart_count: 2,
             action: :give_up,
             failed_child: :child_specs,
             subtree: [AlchemyCore.Entity.Server],
             reason:
               {:start_failed, {:invalid_child_specs, {:error, %RuntimeError{message: message}}}}
           } = second

    assert message =~ "fixture child_specs failure 2"
    assert_receive {:DOWN, ^monitor, :process, ^branch, {:shutdown, :max_restarts}}, 5_000
    assert apply(AlchemyCore.EntitySupervisor, :status, [id]) == :not_found
    assert H.service_pids() == baseline
  end

  test "S2 a child_specs/1 failure on attach is returned as invalid_child_specs" do
    id = H.unique_id(:respec_attach)
    H.attach_telemetry(self(), id)
    before_count = DynamicSupervisor.count_children(AlchemyCore.EntitySupervisor)
    data = %{test_pid: self(), calls: :counters.new(1, []), raise_from: 1}

    assert {:error, {:invalid_child_specs, {:error, %RuntimeError{}}}} =
             apply(AlchemyCore.EntitySupervisor, :attach, [id, RespecEntity, data, []])

    assert apply(AlchemyCore.EntitySupervisor, :status, [id]) == :not_found
    assert DynamicSupervisor.count_children(AlchemyCore.EntitySupervisor) == before_count
    refute_receive {:entity_telemetry, [:alchemy, :entity, :failed], _, %{entity_id: ^id}}, 50
  end

  defp recording_data do
    %{test_pid: self(), active: :atomics.new(1, []), max: :atomics.new(1, [])}
  end

  defp assert_stable(baseline, other_branch, other_server, other_id, id, branch) do
    assert H.service_pids() == baseline
    assert Enum.all?(Map.values(baseline), &Process.alive?/1)
    assert Process.alive?(other_branch) and Process.alive?(other_server)
    assert apply(AlchemyCore.EntitySupervisor, :whereis, [other_id]) == other_server

    assert H.child_pid(branch, AlchemyCore.Entity.Server) ==
             apply(AlchemyCore.EntitySupervisor, :whereis, [id])
  end
end
