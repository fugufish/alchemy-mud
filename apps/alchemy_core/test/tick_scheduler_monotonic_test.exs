defmodule AlchemyCore.TickSchedulerMonotonicTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EventBusHelpers, as: Helpers
  alias AlchemyCore.TestTickClock
  alias AlchemyCore.TickSchedulerHelpers, as: Sched

  @clock_source Path.expand("../lib/alchemy_core/tick_scheduler/clock.ex", __DIR__)
  @scheduler_source Path.expand("../lib/alchemy_core/tick_scheduler.ex", __DIR__)
  # Remote calls that read wall-clock time, sleep, or start non-monotonic timers.
  @forbidden [
    {DateTime, :any},
    {NaiveDateTime, :any},
    {:calendar, :any},
    {:timer, :any},
    {System, :system_time},
    {System, :os_time},
    {:os, :system_time},
    {:os, :timestamp},
    {:erlang, :system_time},
    {:erlang, :timestamp},
    {:erlang, :now},
    {:erlang, :send_after},
    {:erlang, :start_timer},
    {Process, :sleep}
  ]

  test "S7 wall-clock jumps forward and backward do not change tick cadence" do
    Sched.attach_telemetry()
    ctx = Sched.start_scheduler(interval_ms: 100)
    id = Helpers.unique(:monotonic)

    assert {:ok, ^id} =
             Sched.subscribe_system(ctx, Sched.system_spec(id, %{pid: self(), tag: id}))

    wall_jumps = %{3 => 3_600_000, 6 => -7_200_000, 9 => 86_400_000}

    events =
      for n <- 1..12 do
        if delta = wall_jumps[n] do
          wall_before = TestTickClock.wall_ms(ctx.clock)
          :ok = TestTickClock.jump_wall(ctx.clock, delta)
          assert TestTickClock.wall_ms(ctx.clock) == wall_before + delta
        end

        assert Sched.tick(ctx) == ctx.t0 + (n + 1) * ctx.interval
        assert_receive {:tick, ^id, ^n, event}, 5_000
        Sched.await_completion(ctx, id, n)
        event
      end

    scheduled = Enum.map(events, & &1.payload.scheduled_at_ms)
    intervals = scheduled |> Enum.chunk_every(2, 1, :discard) |> Enum.map(fn [a, b] -> b - a end)

    assert Enum.map(events, & &1.payload.number) == Enum.to_list(1..12)
    assert intervals == List.duplicate(ctx.interval, 11)
    assert Enum.map(events, & &1.payload.game_time_ms) == Enum.map(1..12, &(&1 * ctx.interval))

    scheduler = ctx.scheduler

    for n <- 1..12 do
      assert {%{lag_ms: 0}, _meta} =
               Sched.await_wakeup(scheduler, [:alchemy, :tick_scheduler, :tick, :lag], n)
    end
  end

  test "the production clock uses only monotonic time and absolute monotonic timers" do
    calls = remote_calls(@clock_source)

    assert {System, :monotonic_time, [:millisecond]} in calls

    assert Enum.any?(calls, fn
             {Process, :send_after, [_pid, _message, _deadline, opts]} -> opts == [abs: true]
             _ -> false
           end),
           "expected Process.send_after/4 with abs: true"

    for {Process, :send_after, args} <- calls do
      assert length(args) == 4 and List.last(args) == [abs: true]
    end

    for {System, fun, _args} <- calls, do: assert(fun == :monotonic_time)
    assert_no_forbidden(calls, "production clock")
  end

  test "the scheduler never reads wall-clock time" do
    @scheduler_source |> remote_calls() |> assert_no_forbidden("tick scheduler")
  end

  test "the production clock reports monotonic time and fires absolute deadlines" do
    clock = AlchemyCore.TickScheduler.Clock.System
    before = System.monotonic_time(:millisecond)
    now = apply(clock, :monotonic_ms, [nil])
    assert is_integer(now)
    assert now >= before and now <= System.monotonic_time(:millisecond)

    ref = apply(clock, :send_at, [nil, self(), :fired, now + 20])
    assert is_reference(ref)
    assert_receive :fired, 1_000
    assert System.monotonic_time(:millisecond) >= now + 20
  end

  test "the scheduler defaults to the production clock" do
    scheduler = Sched.start_scheduler_process(name: nil, interval_ms: 20)
    id = Helpers.unique(:default_clock)

    assert {:ok, ^id} =
             Sched.subscribe_system(scheduler, Sched.system_spec(id, %{pid: self(), tag: id}))

    assert_receive {:tick, ^id, n1, first}, 2_000
    assert_receive {:tick, ^id, n2, second}, 2_000
    assert n2 == n1 + 1
    assert second.payload.scheduled_at_ms > first.payload.scheduled_at_ms

    # scheduled_at_ms is in the monotonic domain, not Unix wall time.
    assert abs(second.payload.scheduled_at_ms - System.monotonic_time(:millisecond)) < 5_000
  end

  defp assert_no_forbidden(calls, label) do
    for {module, fun, args} <- calls,
        {^module, forbidden} <- @forbidden,
        forbidden in [:any, fun] do
      flunk("#{label} calls #{inspect(module)}.#{fun}/#{length(args)}")
    end
  end

  # Every `Module.fun(args)` call in the file, with literal arguments kept
  # as quoted terms and aliases expanded to module atoms.
  defp remote_calls(path) do
    {:ok, ast} = path |> File.read!() |> Code.string_to_quoted()

    {_ast, calls} =
      Macro.prewalk(ast, [], fn
        {{:., _, [module, fun]}, _, args} = node, acc when is_atom(fun) and is_list(args) ->
          {node, [{expand(module), fun, Enum.map(args, &literal/1)} | acc]}

        node, acc ->
          {node, acc}
      end)

    calls
  end

  defp expand({:__aliases__, _, parts}), do: Module.concat(parts)
  defp expand(module) when is_atom(module), do: module
  defp expand(other), do: other

  defp literal(arg) when is_list(arg), do: Enum.map(arg, &literal/1)
  defp literal({key, value}) when is_atom(key), do: {key, literal(value)}
  defp literal(arg) when is_atom(arg) or is_number(arg), do: arg
  defp literal(_arg), do: :expr
end
