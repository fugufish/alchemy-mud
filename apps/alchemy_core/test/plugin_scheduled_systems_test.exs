defmodule AlchemyCore.PluginScheduledSystemsTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.{TestFixtures, TestPluginStartup}
  alias AlchemyCore.TestFixtures.TickSink

  @interval_override [{:alchemy_core, AlchemyCore.TickScheduler, [interval_ms: 50]}]
  @every_third_target {:scheduled_system, {:scheduled, :every_third}}
  @every_tick_target {:scheduled_system, {:scheduled, :every_tick}}
  @every_third_id {:scheduled, :every_third}
  @every_tick_id {:scheduled, :every_tick}

  test "S8 a manifest :scheduled_systems registration receives ticks per its :every divisor" do
    TestFixtures.load([:scheduled])

    TestPluginStartup.with_peer([:scheduled], [:scheduled], @interval_override, fn peer,
                                                                                   result,
                                                                                   _listener ->
      assert {:ok, _} = result
      collector = start_skip_collector(peer)
      assert {:ok, _sink} = :peer.call(peer, TickSink, :start, [])
      scheduler = :peer.call(peer, Process, :whereis, [AlchemyCore.TickScheduler])

      every_third = await_ticks(peer, :every_third, 4)
      assert_multiples(every_third, 3, @every_third_target)
      assert_accounted(peer, collector, scheduler, @every_third_id, every_third, 3)

      # A bare registration defaults to every: 1.
      every_tick = await_ticks(peer, :every_tick, 6)
      assert_multiples(every_tick, 1, @every_tick_target)
      assert_accounted(peer, collector, scheduler, @every_tick_id, every_tick, 1)
    end)
  end

  test "plugin systems come back after the scheduler restarts" do
    TestFixtures.load([:scheduled])

    TestPluginStartup.with_peer([:scheduled], [:scheduled], @interval_override, fn peer,
                                                                                   result,
                                                                                   _listener ->
      assert {:ok, _} = result
      collector = start_skip_collector(peer)
      assert {:ok, _sink} = :peer.call(peer, TickSink, :start, [])
      before = await_ticks(peer, :every_third, 2)

      old = :peer.call(peer, Process, :whereis, [AlchemyCore.TickScheduler])
      assert is_pid(old)
      true = :peer.call(peer, Process, :exit, [old, :kill])

      # The new scheduler numbers ticks from 1 again. A tick the old one had
      # in flight can still land after the kill, so the window starts after
      # the last drop in tick numbers, at the new scheduler's first delivery.
      after_restart = await_restarted_window(peer, :every_third, length(before), 3)

      new = :peer.call(peer, Process, :whereis, [AlchemyCore.TickScheduler])
      assert is_pid(new) and new != old
      assert_multiples(after_restart, 3, @every_third_target)
      assert_accounted(peer, collector, new, @every_third_id, after_restart, 3)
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

  # Waits until at least `count` ticks follow the last drop in tick numbers
  # among the ticks recorded after the first `skip` ones, and returns them.
  defp await_restarted_window(peer, sink, skip, count, attempts \\ 40)

  defp await_restarted_window(_peer, sink, _skip, count, 0),
    do: flunk("#{inspect(sink)} never recorded #{count} ticks after the restart")

  defp await_restarted_window(peer, sink, skip, count, attempts) do
    recorded = :peer.call(peer, TickSink, :await, [sink, skip + 1, 10_000], 15_000)
    window = recorded |> Enum.drop(skip) |> after_last_drop()

    if length(window) >= count do
      window
    else
      await_ticks(peer, sink, length(recorded) + 1)
      await_restarted_window(peer, sink, skip, count, attempts - 1)
    end
  end

  defp after_last_drop(ticks) do
    ticks
    |> Enum.chunk_while(
      [],
      fn
        {n, _, _} = tick, [{previous, _, _} | _] = chunk when n > previous ->
          {:cont, [tick | chunk]}

        tick, [] ->
          {:cont, [tick]}

        tick, chunk ->
          {:cont, Enum.reverse(chunk), [tick]}
      end,
      fn chunk -> {:cont, Enum.reverse(chunk), []} end
    )
    |> List.last([])
  end

  # Every tick the system received, from the first delivery in the window,
  # is a multiple of `divisor` (strictly increasing, for its own target).
  defp assert_multiples(ticks, divisor, target) do
    numbers = Enum.map(ticks, &elem(&1, 0))

    assert Enum.all?(numbers, &(rem(&1, divisor) == 0)),
           "expected only multiples of #{divisor}, got #{inspect(numbers)}"

    assert numbers == Enum.uniq(Enum.sort(numbers)),
           "expected increasing tick numbers, got #{inspect(numbers)}"

    for {_n, ^target, type} <- ticks, do: assert(type == :system_tick)
    assert Enum.all?(ticks, fn {_n, t, _type} -> t == target end)
  end

  # No multiple of `divisor` between the window's first and last delivery is
  # lost: each one was delivered or withheld by `scheduler` as :busy (the
  # documented skip policy), like the S1 real-timer accounting.
  defp assert_accounted(peer, collector, scheduler, system_id, ticks, divisor) do
    numbers = Enum.map(ticks, &elem(&1, 0))
    busy = busy_skips(peer, collector, scheduler, system_id)

    for n <- hd(numbers)..List.last(numbers)//divisor do
      assert n in numbers or MapSet.member?(busy, n),
             "tick #{n} of #{inspect(system_id)} was neither delivered nor skipped as :busy " <>
               "(delivered #{inspect(numbers)}, busy #{inspect(MapSet.to_list(busy))})"
    end
  end

  # The peer has no distribution, so skipped telemetry is collected inside
  # it: a parked process whose mailbox the existing telemetry forwarder fills,
  # read back with :erlang.process_info/2.
  defp start_skip_collector(peer) do
    collector = :peer.call(peer, :erlang, :spawn, [:timer, :sleep, [:infinity]])

    :ok =
      :peer.call(peer, :telemetry, :attach, [
        {__MODULE__, :skips},
        [:alchemy, :tick_scheduler, :tick, :skipped],
        &AlchemyCore.TickSchedulerHelpers.forward/4,
        collector
      ])

    collector
  end

  defp busy_skips(peer, collector, scheduler, system_id) do
    {:messages, messages} = :peer.call(peer, :erlang, :process_info, [collector, :messages])

    for {:tick_telemetry, ^scheduler, _event, %{count: 1},
         %{system_id: ^system_id, tick_number: n, reason: :busy}} <- messages,
        into: MapSet.new(),
        do: n
  end
end
