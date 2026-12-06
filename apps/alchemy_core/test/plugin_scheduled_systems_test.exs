defmodule AlchemyCore.PluginScheduledSystemsTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.{TestFixtures, TestPluginStartup}
  alias AlchemyCore.TestFixtures.TickSink

  @interval_override [{:alchemy_core, AlchemyCore.TickScheduler, [interval_ms: 20]}]
  @every_third_target {:scheduled_system, {:scheduled, :every_third}}
  @every_tick_target {:scheduled_system, {:scheduled, :every_tick}}

  test "S8 a manifest :scheduled_systems registration receives ticks per its :every divisor" do
    TestFixtures.load([:scheduled])

    TestPluginStartup.with_peer([:scheduled], [:scheduled], @interval_override, fn peer,
                                                                                   result,
                                                                                   _listener ->
      assert {:ok, _} = result
      assert {:ok, _sink} = :peer.call(peer, TickSink, :start, [])

      every_third = await_ticks(peer, :every_third, 4)
      assert_multiples(every_third, 3, @every_third_target)

      # A bare registration defaults to every: 1.
      every_tick = await_ticks(peer, :every_tick, 6)
      assert_multiples(every_tick, 1, @every_tick_target)
    end)
  end

  test "plugin systems come back after the scheduler restarts" do
    TestFixtures.load([:scheduled])

    TestPluginStartup.with_peer([:scheduled], [:scheduled], @interval_override, fn peer,
                                                                                   result,
                                                                                   _listener ->
      assert {:ok, _} = result
      assert {:ok, _sink} = :peer.call(peer, TickSink, :start, [])
      before = await_ticks(peer, :every_third, 2)

      old = :peer.call(peer, Process, :whereis, [AlchemyCore.TickScheduler])
      assert is_pid(old)
      true = :peer.call(peer, Process, :exit, [old, :kill])

      after_restart =
        peer
        |> await_ticks(:every_third, length(before) + 3)
        |> Enum.drop(length(before))

      new = :peer.call(peer, Process, :whereis, [AlchemyCore.TickScheduler])
      assert is_pid(new) and new != old
      assert_multiples(after_restart, 3, @every_third_target)
    end)
  end

  test "plugin system subscriptions come back after the bus subscription process restarts" do
    TestFixtures.load([:scheduled])

    TestPluginStartup.with_peer([:scheduled], [:scheduled], @interval_override, fn peer,
                                                                                   result,
                                                                                   _listener ->
      assert {:ok, _} = result
      assert {:ok, _sink} = :peer.call(peer, TickSink, :start, [])
      before = await_ticks(peer, :every_tick, 2)
      scheduler = :peer.call(peer, Process, :whereis, [AlchemyCore.TickScheduler])

      subscriptions = :peer.call(peer, Process, :whereis, [AlchemyCore.EventBus.Subscriptions])
      true = :peer.call(peer, Process, :exit, [subscriptions, :kill])

      after_restart =
        peer
        |> await_ticks(:every_tick, length(before) + 5)
        |> Enum.drop(length(before))

      assert length(after_restart) >= 5

      assert Enum.all?(after_restart, fn {_n, target, type} ->
               target == @every_tick_target and type == :system_tick
             end)

      assert :peer.call(peer, Process, :whereis, [AlchemyCore.TickScheduler]) == scheduler
    end)
  end

  test "invalid :every metadata fails plugin loading with a tagged error" do
    TestFixtures.load([:bad_scheduled])

    assert {:error, error} =
             apply(AlchemyCore.PluginLoader, :load, [[TestFixtures.app(:bad_scheduled)]])

    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert match?({:invalid_scheduled_system, _detail}, error.reason)
    assert error.plugins == [:bad_scheduled]
    assert Exception.message(error) =~ "bad_scheduled"

    TestPluginStartup.with_peer([:bad_scheduled], fn _peer, result, listener ->
      assert {:error, _} = result
      assert inspect(result) =~ "bad_scheduled"
      assert listener == nil
    end)
  end

  test "a scheduled system module without handle_event/2 is rejected" do
    TestFixtures.load([:scheduled_no_handler])

    assert {:error, error} =
             apply(AlchemyCore.PluginLoader, :load, [[TestFixtures.app(:scheduled_no_handler)]])

    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert match?({:invalid_scheduled_system, _detail}, error.reason)
    assert error.plugins == [:scheduled_no_handler]
  end

  test "a bare :scheduled_systems registration still loads" do
    TestFixtures.load([:all_types])

    assert {:ok, _} =
             apply(AlchemyCore.PluginLoader, :load, [[TestFixtures.app(:all_types)]])
  end

  defp await_ticks(peer, sink, count) do
    :peer.call(peer, TickSink, :await, [sink, count, 10_000], 15_000)
  end

  # Ticks recorded after the sink started: every one a multiple of `divisor`,
  # with none of the multiples missing in between.
  defp assert_multiples(ticks, divisor, target) do
    numbers = Enum.map(ticks, &elem(&1, 0))

    assert Enum.all?(numbers, &(rem(&1, divisor) == 0)),
           "expected multiples of #{divisor}, got #{inspect(numbers)}"

    assert numbers == Enum.to_list(hd(numbers)..List.last(numbers)//divisor),
           "expected consecutive multiples of #{divisor}, got #{inspect(numbers)}"

    for {_n, ^target, type} <- ticks, do: assert(type == :system_tick)
    assert Enum.all?(ticks, fn {_n, t, _type} -> t == target end)
  end
end
