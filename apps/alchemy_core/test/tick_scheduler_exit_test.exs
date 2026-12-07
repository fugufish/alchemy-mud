defmodule AlchemyCore.TickSchedulerExitTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias AlchemyCore.EventBusHelpers, as: Helpers
  alias AlchemyCore.TickSchedulerHelpers, as: Sched

  setup do
    Sched.attach_telemetry()
    :ok
  end

  test "an exiting linked process does not stop the scheduler or reset its ticks" do
    ctx = Sched.start_scheduler(interval_ms: 100)
    scheduler = ctx.scheduler
    id = Helpers.unique(:linked_exit)

    assert {:ok, ^id} =
             Sched.subscribe_system(ctx, Sched.system_spec(id, %{pid: self(), tag: id}))

    Sched.tick(ctx)
    assert_receive {:tick, ^id, 1, _}, 5_000
    Sched.await_completion(ctx, id, 1)

    # A :normal exit from a linked process is ignored silently.
    linked_exit(scheduler, :normal)
    assert Process.alive?(scheduler)

    Sched.tick(ctx)
    assert_receive {:tick, ^id, 2, _}, 5_000
    Sched.await_completion(ctx, id, 2)

    # Any other exit from a process that is not its supervisor is logged and
    # ignored too.
    log = capture_log(fn -> linked_exit(scheduler, :boom) end)
    assert log =~ "ignoring exit :boom"
    assert Process.alive?(scheduler)

    for n <- 3..5 do
      Sched.tick(ctx)
      assert_receive {:tick, ^id, ^n, event}, 5_000
      assert event.payload.number == n
      Sched.await_completion(ctx, id, n)
    end

    assert Process.alive?(scheduler)
    assert Sched.drain_ticks(id) == []
  end

  test "the scheduler still stops when its supervisor shuts it down" do
    clock = start_supervised!({AlchemyCore.TestTickClock, []})
    {:ok, supervisor} = Supervisor.start_link([], strategy: :one_for_one)
    on_exit(fn -> if Process.alive?(supervisor), do: Supervisor.stop(supervisor) end)

    spec = %{
      id: :scheduler,
      start:
        {AlchemyCore.TickScheduler, :start_link,
         [[name: nil, interval_ms: 100, clock: {AlchemyCore.TestTickClock, clock}]]},
      restart: :temporary
    }

    {:ok, scheduler} = Supervisor.start_child(supervisor, spec)
    ref = Process.monitor(scheduler)

    # The supervisor's shutdown exit comes from the parent, so it stops.
    assert :ok = Supervisor.terminate_child(supervisor, :scheduler)
    assert_receive {:DOWN, ^ref, :process, ^scheduler, :shutdown}, 5_000
  end

  # Links a process to the scheduler, lets it exit with `reason`, and waits
  # until the scheduler has handled the exit signal.
  defp linked_exit(scheduler, reason) do
    test_pid = self()

    pid =
      spawn(fn ->
        Process.link(scheduler)
        send(test_pid, :linked)

        receive do
          :exit -> exit(reason)
        end
      end)

    assert_receive :linked, 5_000
    ref = Process.monitor(pid)
    send(pid, :exit)
    assert_receive {:DOWN, ^ref, :process, ^pid, ^reason}, 5_000

    # A synchronous call after the exit signal was delivered.
    _ = :sys.get_state(scheduler)
    :ok
  end
end
