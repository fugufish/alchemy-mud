defmodule AlchemyCore.EventBusAsyncSubscribersTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EventBusHelpers, as: Helpers

  @subscriber_failed [:alchemy, :event_bus, :subscriber, :failed]
  @subscriber_disabled [:alchemy, :event_bus, :subscriber, :disabled]
  @subscriber_dropped [:alchemy, :event_bus, :subscriber, :dropped]

  test "S6 a raising async subscriber reports failure and leaves the bus usable" do
    parent = self()
    type = Helpers.unique(:type)
    other_type = Helpers.unique(:type)
    target = make_ref()
    raiser_id = Helpers.unique(:sub)
    healthy_id = Helpers.unique(:sub)
    other_id = Helpers.unique(:sub)

    Helpers.attach_forwarder(parent, [@subscriber_failed])

    assert {:ok, ^raiser_id} =
             Helpers.subscribe(%{
               id: raiser_id,
               filter: %{type: type},
               mode: :async,
               handler: fn _event ->
                 send(parent, {:raiser_pid, self()})
                 raise "subscriber boom"
               end
             })

    Helpers.on_exit_unsubscribe(raiser_id)

    assert {:ok, ^healthy_id} =
             Helpers.subscribe(%{
               id: healthy_id,
               filter: %{type: type},
               mode: :async,
               handler: fn event ->
                 send(parent, {:healthy, event.payload.token})
                 :ok
               end
             })

    Helpers.on_exit_unsubscribe(healthy_id)

    assert {:ok, _event, _results} =
             Helpers.dispatch(
               Helpers.envelope(%{type: type, target: target, payload: %{token: :one}})
             )

    assert_receive {:raiser_pid, pid_one}
    assert_receive {:healthy, :one}
    assert_failed_telemetry(raiser_id)

    assert {:ok, _event, _results} =
             Helpers.dispatch(
               Helpers.envelope(%{type: type, target: target, payload: %{token: :two}})
             )

    assert_receive {:raiser_pid, pid_two}
    assert pid_two == pid_one
    assert_receive {:healthy, :two}
    assert_failed_telemetry(raiser_id)

    assert {:ok, ^other_id} =
             Helpers.subscribe(%{
               id: other_id,
               filter: %{type: other_type},
               mode: :async,
               handler: fn event ->
                 send(parent, {:other, event.payload.token})
                 :ok
               end
             })

    Helpers.on_exit_unsubscribe(other_id)

    assert {:ok, _event, _results} =
             Helpers.dispatch(
               Helpers.envelope(%{type: other_type, target: target, payload: %{token: :other}})
             )

    assert_receive {:other, :other}
  end

  test "S6 a killed async subscriber is disabled after its crash budget" do
    parent = self()
    type = Helpers.unique(:type)
    target = make_ref()
    killer_id = Helpers.unique(:sub)
    healthy_id = Helpers.unique(:sub)
    probe_attrs = Helpers.envelope(%{type: type, target: target, payload: %{token: :probe}})

    supervisor_pids = %{
      event_bus: Process.whereis(AlchemyCore.EventBus),
      subscriptions: Process.whereis(AlchemyCore.EventBus.Subscriptions),
      subscriber_supervisor: Process.whereis(AlchemyCore.EventBus.SubscriberSupervisor),
      core: Process.whereis(AlchemyCore.Supervisor)
    }

    Helpers.attach_forwarder(parent, [@subscriber_disabled])

    assert {:ok, ^killer_id} =
             Helpers.subscribe(%{
               id: killer_id,
               filter: %{type: type},
               mode: :async,
               handler: fn _event ->
                 send(parent, {:killer, self()})
                 Process.exit(self(), :kill)
               end
             })

    Helpers.on_exit_unsubscribe(killer_id)

    assert {:ok, ^healthy_id} =
             Helpers.subscribe(%{
               id: healthy_id,
               filter: %{type: type},
               mode: :async,
               handler: fn event ->
                 send(parent, {:healthy, self(), event.payload.token})
                 :ok
               end
             })

    Helpers.on_exit_unsubscribe(healthy_id)

    {killer_pids, _current, healthy_pid} =
      Enum.reduce(1..4, {[], current_incarnation(probe_attrs, killer_id), nil}, fn n,
                                                                                   {pids, current,
                                                                                    _healthy} ->
        assert {:ok, _event, _results} =
                 Helpers.dispatch(
                   Helpers.envelope(%{type: type, target: target, payload: %{token: {:kill, n}}})
                 )

        pid =
          receive do
            {:killer, reported} -> reported
          after
            2_000 -> flunk("killer subscriber did not run for event #{n}")
          end

        assert pid == current.pid
        assert_receive {:healthy, healthy_pid, {:kill, ^n}}

        next =
          if n < 4 do
            await_new_incarnation(probe_attrs, killer_id, current)
          else
            current
          end

        {[pid | pids], next, healthy_pid}
      end)

    killer_pids = Enum.reverse(killer_pids)
    assert length(Enum.uniq(killer_pids)) == 4

    assert_receive {:telemetry, @subscriber_disabled, _measurements,
                    %{subscription_id: ^killer_id}},
                   2_000

    for n <- 1..2 do
      assert {:ok, _event, _results} =
               Helpers.dispatch(
                 Helpers.envelope(%{type: type, target: target, payload: %{token: {:after, n}}})
               )

      assert_receive {:healthy, ^healthy_pid, {:after, ^n}}
      refute_receive {:killer, _pid}, 50
    end

    assert_supervisors_unchanged(supervisor_pids)
    refute_killer_registered(probe_attrs, killer_id, healthy_pid)
  end

  test "S7 a restarted subscriber keeps a fresh counter across a stale deliver" do
    parent = self()
    type = Helpers.unique(:type)
    target = make_ref()
    subscription_id = Helpers.unique(:sub)

    Helpers.attach_forwarder(parent, [@subscriber_dropped])

    assert {:ok, ^subscription_id} =
             Helpers.subscribe(%{
               id: subscription_id,
               filter: %{type: type, target: target},
               mode: :async,
               queue_limit: 2,
               handler: fn event ->
                 if event.payload[:kill] do
                   send(parent, {:killer, self()})
                   Process.exit(self(), :kill)
                 else
                   send(parent, {:got, event.payload.n})
                   :ok
                 end
               end
             })

    Helpers.on_exit_unsubscribe(subscription_id)

    probe = Helpers.envelope(%{type: type, target: target, payload: %{n: 0}})
    state = current_incarnation(probe, subscription_id)
    state = run_incarnation_cycle(probe, subscription_id, state, 1)
    _state = run_incarnation_cycle(probe, subscription_id, state, 2)
  end

  defp run_incarnation_cycle(probe, subscription_id, previous, cycle) do
    assert {:ok, _event, _results} =
             Helpers.dispatch(Map.update!(probe, :payload, &Map.put(&1, :kill, true)))

    assert_receive {:killer, pid}
    assert pid == previous.pid

    restarted = await_new_incarnation(probe, subscription_id, previous)
    assert restarted.ref != previous.ref
    assert restarted.counter != previous.counter
    assert restarted.pid != previous.pid
    assert Process.alive?(restarted.pid)

    {:ok, stale_event} = Helpers.event_new(probe)

    for _ <- 1..5 do
      Helpers.subscriber_deliver(previous.entry, previous.pid, stale_event)
    end

    assert :atomics.get(restarted.counter, 1) == 0
    drain_full_drops(subscription_id)

    for offset <- 0..1 do
      n = cycle * 10 + offset

      assert {:ok, _event, _results} =
               Helpers.dispatch(Map.put(probe, :payload, %{n: n}))

      assert_receive {:got, ^n}
    end

    assert drain_full_drops(subscription_id) == []
    restarted
  end

  defp current_incarnation(attrs, subscription_id) do
    {:ok, event} = Helpers.event_new(attrs)
    entry = find_entry!(event, subscription_id)
    assert {:ok, pid} = Helpers.subscriber_resolve(entry)
    assert Process.alive?(pid)

    %{
      entry: entry,
      ref: entry.ref,
      counter: entry.counter,
      pid: pid
    }
  end

  defp await_new_incarnation(attrs, subscription_id, previous) do
    deadline = System.monotonic_time(:millisecond) + 5_000
    poll_incarnation(attrs, subscription_id, previous, deadline)
  end

  defp poll_incarnation(attrs, subscription_id, previous, deadline) do
    {:ok, event} = Helpers.event_new(attrs)

    case find_entry(event, subscription_id) do
      %{ref: ref, counter: counter} = entry
      when ref != previous.ref and counter != previous.counter ->
        case Helpers.subscriber_resolve(entry) do
          {:ok, pid} when pid != previous.pid ->
            if Process.alive?(pid) do
              %{entry: entry, ref: ref, counter: counter, pid: pid}
            else
              retry_incarnation(attrs, subscription_id, previous, deadline)
            end

          _ ->
            retry_incarnation(attrs, subscription_id, previous, deadline)
        end

      _ ->
        retry_incarnation(attrs, subscription_id, previous, deadline)
    end
  end

  defp retry_incarnation(attrs, subscription_id, previous, deadline) do
    if System.monotonic_time(:millisecond) >= deadline do
      flunk("subscriber #{inspect(subscription_id)} did not publish a fresh incarnation")
    else
      receive do
      after
        5 -> :ok
      end

      poll_incarnation(attrs, subscription_id, previous, deadline)
    end
  end

  defp find_entry!(event, subscription_id) do
    find_entry(event, subscription_id) ||
      flunk("no snapshot entry for #{inspect(subscription_id)}")
  end

  # Subscriptions.match/1 returns a flat list of %AlchemyCore.EventBus.Subscription{}
  # structs. Each entry has :id, :ref, and :counter.
  defp find_entry(event, subscription_id) do
    entries = Helpers.subscriptions_match(event)

    unless is_list(entries) do
      flunk(
        "Subscriptions.match/1 must return a list of %Subscription{} entries, got: #{inspect(entries)}"
      )
    end

    Enum.find(entries, fn entry ->
      unless match?(%{id: _, ref: _, counter: _}, entry) do
        flunk("snapshot entry must include :id, :ref, and :counter, got: #{inspect(entry)}")
      end

      entry.id == subscription_id
    end)
  end

  defp assert_failed_telemetry(subscription_id) do
    assert_receive {:telemetry, @subscriber_failed, measurements,
                    %{subscription_id: ^subscription_id}},
                   2_000

    assert measurements.count == 1
  end

  defp assert_supervisors_unchanged(pids) do
    for {name, pid} <- pids do
      assert is_pid(pid), "#{name} was not running"
      assert Process.alive?(pid)

      assert whereis_supervisor(name) == pid
    end
  end

  defp whereis_supervisor(:event_bus), do: Process.whereis(AlchemyCore.EventBus)
  defp whereis_supervisor(:subscriptions), do: Process.whereis(AlchemyCore.EventBus.Subscriptions)

  defp whereis_supervisor(:subscriber_supervisor),
    do: Process.whereis(AlchemyCore.EventBus.SubscriberSupervisor)

  defp whereis_supervisor(:core), do: Process.whereis(AlchemyCore.Supervisor)

  defp refute_killer_registered(attrs, killer_id, healthy_pid) do
    {:ok, event} = Helpers.event_new(attrs)
    entries = Helpers.subscriptions_match(event)

    unless is_list(entries) do
      flunk(
        "Subscriptions.match/1 must return a list of %Subscription{} entries, got: #{inspect(entries)}"
      )
    end

    refute Enum.any?(entries, &(Map.get(&1, :id) == killer_id))

    child_pids =
      AlchemyCore.EventBus.SubscriberSupervisor
      |> Process.whereis()
      |> Supervisor.which_children()
      |> Enum.flat_map(fn {_id, pid, _type, _modules} ->
        if is_pid(pid), do: [pid], else: []
      end)

    assert child_pids == [healthy_pid]
  end

  defp drain_full_drops(subscription_id, acc \\ []) do
    receive do
      {:telemetry, @subscriber_dropped, _measurements,
       %{reason: :full, subscription_id: ^subscription_id}} ->
        drain_full_drops(subscription_id, [:full | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
