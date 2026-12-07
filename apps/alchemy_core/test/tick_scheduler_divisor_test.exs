defmodule AlchemyCore.TickSchedulerDivisorTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EventBusHelpers, as: Helpers
  alias AlchemyCore.TickSchedulerHelpers, as: Sched

  setup do
    Sched.attach_telemetry()
    %{ctx: Sched.start_scheduler(interval_ms: 100)}
  end

  test "S2 a divisor-4 system receives exactly the multiples of 4, in order", %{ctx: ctx} do
    id = Helpers.unique(:every_fourth)

    assert {:ok, ^id} =
             Sched.subscribe_system(
               ctx,
               Sched.system_spec(id, %{pid: self(), tag: id}, divisor: 4)
             )

    assert %{^id => [4, 8, 12, 16, 20]} = run_ticks(ctx, 1..21, [{id, 4}])
  end

  test "S3 divisors 2 and 3 each get their own multiples, both get the shared ones",
       %{ctx: ctx} do
    two = Helpers.unique(:every_second)
    three = Helpers.unique(:every_third)

    for {id, divisor} <- [{two, 2}, {three, 3}] do
      assert {:ok, ^id} =
               Sched.subscribe_system(
                 ctx,
                 Sched.system_spec(id, %{pid: self(), tag: id}, divisor: divisor)
               )
    end

    received = run_ticks(ctx, 1..13, [{two, 2}, {three, 3}])

    assert received[two] == [2, 4, 6, 8, 10, 12]
    assert received[three] == [3, 6, 9, 12]
  end

  test "a system without a divisor receives every tick", %{ctx: ctx} do
    id = Helpers.unique(:every)

    assert {:ok, ^id} =
             Sched.subscribe_system(ctx, Sched.system_spec(id, %{pid: self(), tag: id}))

    assert %{^id => [1, 2, 3, 4, 5, 6]} = run_ticks(ctx, 1..6, [{id, 1}])
  end

  test "an unsubscribed system receives no later ticks", %{ctx: ctx} do
    id = Helpers.unique(:leaving)

    assert {:ok, ^id} =
             Sched.subscribe_system(ctx, Sched.system_spec(id, %{pid: self(), tag: id}))

    assert %{^id => [1, 2]} = run_ticks(ctx, 1..2, [{id, 1}])
    assert :ok = Sched.unsubscribe_system(ctx, id)
    run_ticks(ctx, 3..5, [])

    assert Sched.drain_ticks(id) == []
  end

  # Fires each tick and waits for every eligible system to finish it, so the
  # next tick never finds a system busy. Returns the tick numbers each system
  # received, including any unexpected ones left in the mailbox.
  defp run_ticks(ctx, range, systems) do
    received =
      Enum.reduce(range, %{}, fn n, acc ->
        Sched.tick(ctx)

        for {id, divisor} <- systems, rem(n, divisor) == 0, reduce: acc do
          acc ->
            assert_receive {:tick, ^id, ^n, event}, 5_000
            assert event.target == {:scheduled_system, id}
            Sched.await_completion(ctx, id, n)
            Map.update(acc, id, [n], &(&1 ++ [n]))
        end
      end)

    Map.new(systems, fn {id, _} -> {id, Map.get(received, id, []) ++ Sched.drain_ticks(id)} end)
  end
end
