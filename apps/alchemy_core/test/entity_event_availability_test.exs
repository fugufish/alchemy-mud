defmodule AlchemyCore.EntityEventAvailabilityTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EntityHelpers, as: H
  alias AlchemyCore.FixtureEntities.SlowRestartEntity

  test "S3 synchronous dispatch reports absent and restarting entities promptly" do
    absent = H.unique_id(:absent)
    assert {:error, :entity_not_found} = AlchemyCore.EventBus.dispatch(H.event(absent, :probe))

    id = H.unique_id(:restarting)
    H.attach!(id, SlowRestartEntity, %{test_pid: self(), starts: :counters.new(1, [])})

    assert {:error, :entity_restarting} =
             AlchemyCore.EventBus.dispatch(H.event(id, :crash, %{crash: :x}))

    assert_receive {:init, blocked_server}, 5_000
    on_exit(fn -> send(blocked_server, :go) end)
    assert apply(AlchemyCore.EntitySupervisor, :status, [id]) == :restarting

    parent = self()

    caller =
      spawn(fn ->
        start = System.monotonic_time(:millisecond)
        result = AlchemyCore.EventBus.dispatch(H.event(id, :probe), timeout: 5_000)
        send(parent, {:dispatch_result, result, System.monotonic_time(:millisecond) - start})

        receive do
          :done -> :ok
        end
      end)

    assert_receive {:dispatch_result, {:error, :entity_restarting}, elapsed}, 1_000
    assert elapsed < 100
    assert Process.alive?(caller)
    send(caller, :done)
    send(blocked_server, :go)
    H.await_running(id)
  end

  test "S4 async drops are counted and never replayed" do
    absent = H.unique_id(:absent_drop)
    id = H.unique_id(:restarting_drop)
    H.attach_telemetry(self(), absent)
    H.attach_telemetry(self(), id)
    H.attach!(id, SlowRestartEntity, %{test_pid: self(), starts: :counters.new(1, [])})

    assert {:error, :entity_restarting} =
             AlchemyCore.EventBus.dispatch(H.event(id, :crash, %{crash: :x}))

    assert_receive {:init, blocked_server}, 5_000
    on_exit(fn -> send(blocked_server, :go) end)
    assert apply(AlchemyCore.EntitySupervisor, :status, [id]) == :restarting

    submitted =
      for {entity_id, reason} <- [{absent, :entity_not_found}, {id, :entity_restarting}],
          n <- 1..3 do
        assert {:ok, event} = AlchemyCore.EventBus.emit(H.event(entity_id, {:dropped, n}))
        {event.id, entity_id, reason, event.type}
      end

    dropped =
      for _ <- 1..6 do
        assert_receive {:entity_telemetry, [:alchemy, :entity, :event, :dropped], %{count: 1},
                        metadata},
                       5_000

        {metadata.event_id, metadata.entity_id, metadata.reason, metadata.type}
      end

    assert Enum.sort(dropped) == Enum.sort(submitted)
    refute_receive {:entity_telemetry, [:alchemy, :entity, :event, :dropped], _, _}, 50
    send(blocked_server, :go)
    H.await_running(id)

    assert {:ok, _event, [{{:entity, ^id}, :probe} | _]} =
             AlchemyCore.EventBus.dispatch(H.event(id, :probe))

    assert_receive {:handling, :probe, _, _, _}, 5_000
    refute_receive {:handling, {:dropped, _}, _, _, _}, 50
  end
end
