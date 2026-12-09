defmodule AlchemyCore.TickSchedulerUnsubscribeTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EventBus.Subscriptions
  alias AlchemyCore.EventBusHelpers, as: Helpers
  alias AlchemyCore.TickScheduler
  alias AlchemyCore.TickScheduler.SystemSubscription
  alias AlchemyCore.TickSchedulerHelpers, as: Sched

  @lag [:alchemy, :tick_scheduler, :tick, :lag]
  @skipped [:alchemy, :tick_scheduler, :tick, :skipped]
  @failed [:alchemy, :tick_scheduler, :system, :failed]

  # The steps of subscribe_system/2 are driven one by one through the
  # scheduler's internal calls (reserve, then the caller's install, then
  # complete_reservation/5), so the races below happen in a fixed order.

  test "a stale reservation cannot activate the id's new owner, and its late install is reconciled away" do
    ctx = Sched.start_scheduler(interval_ms: 100)
    scheduler = ctx.scheduler
    id = Helpers.unique(:stale_owned)
    a_spec = Sched.system_spec(id, %{pid: self(), tag: {:a, id}})
    b_spec = Sched.system_spec(id, %{pid: self(), tag: {:b, id}})

    # Caller A reserves the id but has not installed or activated yet.
    assert {:ok, namespace, a_system, a_token} =
             GenServer.call(scheduler, {:reserve_system, a_spec})

    # The id is unsubscribed, then caller B subscribes it completely.
    assert :ok = Sched.unsubscribe_system(ctx, id)
    assert {:ok, ^id} = Sched.subscribe_system(ctx, b_spec)
    assert bus_config(namespace, id) == b_spec.config

    # A's install lands late and overwrites B's subscription.
    assert :ok = SystemSubscription.install(namespace, a_system)
    assert bus_config(namespace, id) == a_spec.config

    # A's activate and cancel carry a stale token: neither touches B.
    assert {:error, :stale_reservation} =
             TickScheduler.complete_reservation(scheduler, namespace, a_system, a_token, :ok)

    assert {:error, :stale_reservation, :owned} =
             GenServer.call(scheduler, {:cancel_system, id, a_token})

    # The scheduler reconciles the id for B; A's handler never runs.
    first = tick_until_delivered(ctx, id, {:b, id}, {:a, id}, 1..30)
    assert bus_config(namespace, id) == b_spec.config

    Sched.tick(ctx)
    n = first + 1
    assert_receive {:tick, {:b, ^id}, ^n, _}, 5_000
    Sched.await_completion(ctx, id, n)
    refute_received {:tick, {:a, ^id}, _, _}
    assert :ok = Sched.unsubscribe_system(ctx, id)
  end

  test "a stale reservation with no current owner removes the subscription it installed" do
    ctx = Sched.start_scheduler(interval_ms: 100)
    scheduler = ctx.scheduler
    id = Helpers.unique(:stale_unowned)
    spec = Sched.system_spec(id, %{pid: self(), tag: id})

    assert {:ok, namespace, system, token} = GenServer.call(scheduler, {:reserve_system, spec})
    assert :ok = Sched.unsubscribe_system(ctx, id)

    # The caller's install lands after the unsubscribe.
    assert :ok = SystemSubscription.install(namespace, system)
    assert bus_config(namespace, id) == spec.config

    assert {:error, :stale_reservation} =
             TickScheduler.complete_reservation(scheduler, namespace, system, token, :ok)

    assert bus_config(namespace, id) == :none

    # The id was never activated: it gets no ticks and can be subscribed anew.
    Sched.tick(ctx)
    refute_received {:tick, ^id, _, _}
    assert {:ok, ^id} = Sched.subscribe_system(ctx, spec)
    assert :ok = Sched.unsubscribe_system(ctx, id)
  end

  test "a reconcile from an older membership is rerun, so the current handler ends up installed" do
    name = Helpers.unique(:fenced_scheduler)
    ctx = Sched.start_scheduler(interval_ms: 100, name: name)
    scheduler = ctx.scheduler
    id = Helpers.unique(:fenced)
    old_spec = Sched.system_spec(id, %{pid: self(), tag: {:old, id}})
    new_spec = Sched.system_spec(id, %{pid: self(), tag: {:new, id}})
    bus_id = Sched.bus_id(name, id)
    Helpers.on_exit_unsubscribe(bus_id)

    assert {:ok, ^id} = Sched.subscribe_system(ctx, old_spec)
    Sched.tick(ctx)
    assert_receive {:tick, {:old, ^id}, 1, _}, 5_000
    Sched.await_completion(ctx, id, 1)

    # Drop the bus subscription and suspend the bus subscription server:
    # tick 2 finds no handler, and the reconcile it starts takes the old
    # membership and then blocks installing it.
    assert :ok = Helpers.unsubscribe_if_exported(bus_id)
    subscriptions = Process.whereis(Subscriptions)
    :ok = :sys.suspend(subscriptions)
    on_exit(fn -> resume(subscriptions) end)

    Sched.tick(ctx)
    Sched.await_completion(ctx, id, 2)

    assert_receive {:tick_telemetry, ^scheduler, @failed, %{count: 1},
                    %{system_id: ^id, tick_number: 2, reason: :no_subscriber}}

    # Membership changes under the blocked reconcile: the id is unsubscribed
    # and re-subscribed with another handler config.
    # The bus subscription is already gone (and the bus is suspended), so
    # the removal step is just releasing the id's lease.
    assert {:ok, ^name, lease} = GenServer.call(scheduler, {:unsubscribe_system, id})
    assert :ok = GenServer.call(scheduler, {:release_id, id, lease})

    assert {:ok, ^name, _system, token} = GenServer.call(scheduler, {:reserve_system, new_spec})
    assert :ok = GenServer.call(scheduler, {:activate_system, id, token, :ok})

    # The blocked reconcile now installs the old spec and reports success;
    # the generation fence makes the scheduler reconcile again.
    :ok = :sys.resume(subscriptions)

    tick_until_delivered(ctx, id, {:new, id}, {:old, id}, 3..40)
    assert bus_config(name, id) == new_spec.config
    refute_received {:tick, {:old, ^id}, _, _}
  end

  test "an id is held while its bus subscription is removed, so a new subscription survives" do
    ctx = Sched.start_scheduler(interval_ms: 100)
    scheduler = ctx.scheduler
    id = Helpers.unique(:removing)
    old_spec = Sched.system_spec(id, %{pid: self(), tag: {:old, id}})
    new_spec = Sched.system_spec(id, %{pid: self(), tag: {:new, id}})

    assert {:ok, ^id} = Sched.subscribe_system(ctx, old_spec)
    Sched.tick(ctx)
    assert_receive {:tick, {:old, ^id}, 1, _}, 5_000
    Sched.await_completion(ctx, id, 1)

    # unsubscribe_system/2 step by step: the scheduler drops the system and
    # leases the id to this caller, which has not removed the bus
    # subscription yet.
    assert {:ok, namespace, lease} = GenServer.call(scheduler, {:unsubscribe_system, id})
    assert bus_config(namespace, id) == old_spec.config

    # A concurrent subscribe cannot take the id during the removal.
    assert {:error, {:draining, ^id}} = Sched.subscribe_system(ctx, new_spec)
    assert bus_config(namespace, id) == old_spec.config

    # The late removal, then the release.
    assert :ok = SystemSubscription.remove(namespace, id)
    assert :ok = GenServer.call(scheduler, {:release_id, id, lease})
    assert {:error, :not_found} = GenServer.call(scheduler, {:release_id, id, lease})

    # The new subscription installs after the removal and stays intact.
    assert {:ok, ^id} = Sched.subscribe_system(ctx, new_spec)
    assert bus_config(namespace, id) == new_spec.config

    for n <- 2..3 do
      Sched.tick(ctx)
      assert_receive {:tick, {:new, ^id}, ^n, _}, 5_000
      Sched.await_completion(ctx, id, n)
    end

    assert bus_config(namespace, id) == new_spec.config
    refute_received {:tick, {:old, ^id}, _, _}
    refute_received {:tick_telemetry, ^scheduler, @failed, _, %{system_id: ^id}}
    assert :ok = Sched.unsubscribe_system(ctx, id)
  end

  test "a caller that dies mid-removal releases the id and its leftover subscription is removed" do
    ctx = Sched.start_scheduler(interval_ms: 100)
    scheduler = ctx.scheduler
    id = Helpers.unique(:removal_crash)
    old_spec = Sched.system_spec(id, %{pid: self(), tag: {:old, id}})
    new_spec = Sched.system_spec(id, %{pid: self(), tag: {:new, id}})

    assert {:ok, ^id} = Sched.subscribe_system(ctx, old_spec)

    # The removing caller takes the lease and dies before removing anything.
    # Suspend the scheduler once the lease is granted so its :DOWN cannot
    # start reconcile until the bus has been read. That task removes the
    # leftover subscription, and a fast run was winning the race.
    test_pid = self()
    on_exit(fn -> resume(scheduler) end)

    remover =
      spawn(fn ->
        reply = GenServer.call(scheduler, {:unsubscribe_system, id})
        :ok = :sys.suspend(scheduler)
        send(test_pid, {:leased, reply})
      end)

    assert_receive {:leased, {:ok, namespace, _lease}}, 5_000

    try do
      ref = Process.monitor(remover)
      assert_receive {:DOWN, ^ref, :process, ^remover, _}, 5_000
      assert bus_config(namespace, id) == old_spec.config
    after
      resume(scheduler)
    end

    # Resume lets the scheduler take the remover's :DOWN: the lease drops and
    # the cleanup reconcile removes the leftover subscription. Settle first so
    # the new subscribe does not race that removal.
    :ok = Sched.await_settled(ctx, id)
    assert {:ok, ^id} = await_resubscribed(ctx, new_spec)

    # The cleanup reconcile never leaves the old handler installed.
    tick_until_delivered(ctx, id, {:new, id}, {:old, id}, 1..30)
    assert bus_config(namespace, id) == new_spec.config
    assert :ok = Sched.unsubscribe_system(ctx, id)
  end

  setup do
    Sched.attach_telemetry()
    :ok
  end

  test "an in-flight system drains before its id can be re-subscribed, without stale replay" do
    ctx = Sched.start_scheduler(interval_ms: 100, dispatch_timeout_ms: 30_000)
    scheduler = ctx.scheduler
    id = Helpers.unique(:draining)
    barrier = Helpers.start_barrier()
    spec = Sched.system_spec(id, %{pid: self(), tag: id, barrier: barrier})

    assert {:ok, ^id} = Sched.subscribe_system(ctx, spec)

    Sched.tick(ctx)
    assert_receive {:tick, ^id, 1, _}, 5_000
    assert [task] = Sched.dispatch_tasks(scheduler)

    # Unsubscribe while tick 1 is blocked in the handler.
    assert :ok = Sched.unsubscribe_system(ctx, id)
    assert {:error, {:draining, ^id}} = Sched.subscribe_system(ctx, spec)
    assert {:error, :not_found} = Sched.unsubscribe_system(ctx, id)

    # A draining id gets no ticks and no skipped events.
    Sched.tick(ctx)
    refute_received {:tick_telemetry, ^scheduler, @skipped, _, %{system_id: ^id}}
    assert {:error, {:draining, ^id}} = Sched.subscribe_system(ctx, spec)

    task_ref = Process.monitor(task)
    Helpers.release(barrier)
    assert_receive {:DOWN, ^task_ref, :process, ^task, _reason}, 5_000

    assert {:ok, ^id} = await_resubscribed(ctx, spec)

    # The unsubscribed tick reports no completion.
    refute_received {:tick_telemetry, ^scheduler, @lag, _, %{system_id: ^id, tick_number: 1}}

    # The new subscription receives only fresh ticks.
    Sched.tick(ctx)
    assert_receive {:tick, ^id, 3, event}, 5_000
    assert event.payload.number == 3
    Sched.await_completion(ctx, id, 3)

    Sched.tick(ctx)
    assert_receive {:tick, ^id, 4, _}, 5_000
    Sched.await_completion(ctx, id, 4)

    assert Sched.drain_ticks(id) == []
    assert Process.alive?(scheduler)
  end

  test "an idle system can be re-subscribed at once" do
    ctx = Sched.start_scheduler(interval_ms: 100)
    id = Helpers.unique(:idle_resubscribe)
    spec = Sched.system_spec(id, %{pid: self(), tag: id})

    assert {:ok, ^id} = Sched.subscribe_system(ctx, spec)
    Sched.tick(ctx)
    assert_receive {:tick, ^id, 1, _}, 5_000
    Sched.await_completion(ctx, id, 1)

    assert :ok = Sched.unsubscribe_system(ctx, id)
    assert {:ok, ^id} = Sched.subscribe_system(ctx, spec)

    Sched.tick(ctx)
    assert_receive {:tick, ^id, 2, _}, 5_000
    Sched.await_completion(ctx, id, 2)
    assert Sched.drain_ticks(id) == []
  end

  # The scheduler clears the tombstone after consuming the task's result and
  # :DOWN, which may land just after the test sees the task exit.
  defp await_resubscribed(ctx, spec, attempts \\ 200)

  defp await_resubscribed(_ctx, spec, 0),
    do: flunk("#{inspect(spec.id)} stayed draining after its dispatch finished")

  defp await_resubscribed(ctx, spec, attempts) do
    case Sched.subscribe_system(ctx, spec) do
      {:error, {:draining, _id}} ->
        Process.sleep(5)
        await_resubscribed(ctx, spec, attempts - 1)

      other ->
        other
    end
  end

  # Settles scheduler-side reconcile and cleanup work before each tick, then
  # ticks until system `id` delivers to the handler tagged `tag`. The range
  # is a safety cap. Withheld ticks must be :reconciling, and a dispatch that
  # found no handler just continues; a delivery to `stale_tag` fails the test.
  defp tick_until_delivered(%{scheduler: scheduler} = ctx, id, tag, stale_tag, range) do
    Enum.find_value(range, fn n ->
      Sched.await_settled(ctx, id)
      Sched.tick(ctx)

      receive do
        {:tick, ^tag, ^n, _event} ->
          Sched.await_completion(ctx, id, n)
          n

        {:tick, ^stale_tag, ^n, _event} ->
          flunk("tick #{n} reached the superseded handler #{inspect(stale_tag)}")

        {:tick_telemetry, ^scheduler, @skipped, %{count: 1},
         %{system_id: ^id, tick_number: ^n, reason: reason}} ->
          assert reason == :reconciling
          nil

        {:tick_telemetry, ^scheduler, @lag, _, %{system_id: ^id, tick_number: ^n}} ->
          nil
      after
        5_000 -> flunk("tick #{n} had no outcome for #{inspect(id)}")
      end
    end) || flunk("#{inspect(id)} never reached #{inspect(tag)}")
  end

  # The config of the installed bus subscription for `id`, or :none.
  defp bus_config(namespace, id) do
    bus_id = Sched.bus_id(namespace, id)

    case Enum.find(Subscriptions.snapshot().sync, &(&1.id == bus_id)) do
      nil -> :none
      subscription -> subscription.config
    end
  end

  defp resume(pid) do
    if Process.alive?(pid), do: :sys.resume(pid)
  catch
    _kind, _reason -> :ok
  end
end
