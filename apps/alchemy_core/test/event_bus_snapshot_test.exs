defmodule AlchemyCore.EventBusSnapshotTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.{EventBusHelpers, TestFixtures}

  @owner :snap
  @installs 200
  @dispatches 500

  setup do
    EventBusHelpers.on_exit_clear_plugins()
    :ok
  end

  test "install_plugin_handlers replaces the sync snapshot atomically" do
    type = EventBusHelpers.unique(:type)
    target = make_ref()
    set_a = sync_set(type, :a)
    set_b = sync_set(type, :b)
    a_ids = ids(:a)
    b_ids = ids(:b)
    attrs = EventBusHelpers.envelope(%{type: type, target: target, payload: %{}})

    assert :ok = EventBusHelpers.install_plugin_handlers(set_a)

    installer =
      Task.async(fn ->
        Enum.each(1..@installs, fn n ->
          set = if rem(n, 2) == 1, do: set_b, else: set_a
          :ok = EventBusHelpers.install_plugin_handlers(set)
        end)
      end)

    dispatcher =
      Task.async(fn ->
        Enum.map(1..@dispatches, fn _ ->
          EventBusHelpers.dispatch(attrs)
        end)
      end)

    Task.await(installer, 60_000)

    dispatcher
    |> Task.await(60_000)
    |> Enum.each(fn
      {:ok, _event, results} ->
        assert Enum.map(results, &elem(&1, 0)) in [a_ids, b_ids]

      other ->
        flunk("dispatch failed during snapshot replacement: #{inspect(other)}")
    end)
  end

  test "install_plugin_handlers never delivers one async event to both sets" do
    parent = self()
    type = EventBusHelpers.unique(:type)
    target = make_ref()
    attrs = EventBusHelpers.envelope(%{type: type, target: target, payload: %{n: 0}})
    set_a = async_set(type, :a, parent)
    set_b = async_set(type, :b, parent)

    assert :ok = EventBusHelpers.install_plugin_handlers(set_a)

    installer =
      Task.async(fn ->
        Enum.each(1..@installs, fn n ->
          set = if rem(n, 2) == 1, do: set_b, else: set_a
          :ok = EventBusHelpers.install_plugin_handlers(set)
        end)
      end)

    dispatcher =
      Task.async(fn ->
        Enum.each(1..@dispatches, fn n ->
          :ok = check_dispatch(EventBusHelpers.dispatch(Map.put(attrs, :payload, %{n: n})))
        end)
      end)

    Task.await(installer, 60_000)
    Task.await(dispatcher, 60_000)
    await_idle(attrs)

    deliveries = drain_deliveries(%{})
    assert map_size(deliveries) > 0

    Enum.each(deliveries, fn {event_id, tags} ->
      assert tags in [[:a], [:b]],
             "event #{inspect(event_id)} was delivered to #{inspect(tags)}"
    end)
  end

  defp sync_set(type, which) do
    first = {:snap, :"#{which}1"}
    second = {:snap, :"#{which}2"}

    [
      registration(first, type, :sync, 0, first),
      registration(second, type, :sync, 1, second)
    ]
  end

  defp async_set(type, tag, parent) do
    [registration({:snap, tag}, type, :async, 0, {:forward, parent, tag})]
  end

  defp registration(key, type, mode, order, config) do
    TestFixtures.registration(:event_handlers, key, @owner, TestFixtures.EventHandler, %{
      filter: %{type: type},
      mode: mode,
      order: order,
      config: config
    })
  end

  defp ids(which) do
    [
      {:plugin, @owner, {:snap, :"#{which}1"}},
      {:plugin, @owner, {:snap, :"#{which}2"}}
    ]
  end

  defp check_dispatch({:ok, _event, _results}), do: :ok
  defp check_dispatch(other), do: other

  defp await_idle(attrs) do
    deadline = System.monotonic_time(:millisecond) + 5_000
    poll_idle(attrs, deadline)
  end

  defp poll_idle(attrs, deadline) do
    {:ok, event} = EventBusHelpers.event_new(attrs)
    entries = EventBusHelpers.subscriptions_match(event)

    if idle?(entries) do
      :ok
    else
      if System.monotonic_time(:millisecond) >= deadline do
        flunk("async subscribers did not drain after snapshot replacement")
      else
        receive do
        after
          5 -> :ok
        end

        poll_idle(attrs, deadline)
      end
    end
  end

  defp idle?(entries) do
    Enum.all?(List.wrap(entries), fn entry ->
      counter = Map.get(entry, :counter)
      queued = is_reference(counter) and :atomics.get(counter, 1) > 0

      mailbox =
        case EventBusHelpers.subscriber_resolve(entry) do
          {:ok, pid} ->
            case Process.info(pid, :message_queue_len) do
              {:message_queue_len, len} -> len > 0
              _ -> false
            end

          _ ->
            false
        end

      not queued and not mailbox
    end)
  end

  defp drain_deliveries(acc) do
    receive do
      {:delivered, tag, event_id} ->
        drain_deliveries(Map.update(acc, event_id, [tag], &[tag | &1]))
    after
      0 -> acc
    end
  end
end
