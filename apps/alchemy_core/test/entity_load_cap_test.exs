defmodule AlchemyCore.EntityLoadCapTest do
  # S10: at most load_cap loader prepare calls run at once, then every child attaches.
  use ExUnit.Case, async: false

  alias AlchemyCore.EntityHelpers, as: H
  alias AlchemyCore.EntitySupervisor
  alias AlchemyCore.TestFixtures.EntityLifecycle, as: Types

  setup do
    H.setup_lifecycle!()
  end

  test "S10 loader prepare stays within load_cap and then attaches every child", %{opts: opts} do
    assert {:ok, world_id} = H.spawn_registered(Types.container_key(), nil, %{}, opts)

    children =
      for _ <- 1..5 do
        H.stored_entity!(:probe_item, world_id)
      end

    for child <- children, do: H.detach_later(child.id)
    ids = Enum.map(children, & &1.id)

    H.put_config(AlchemyCore.Entity.Loader, load_cap: 2)
    assert Application.get_env(:alchemy_core, AlchemyCore.Entity.Loader)[:load_cap] == 2

    gate = start_gate()
    on_exit(fn -> send(gate, :release_all) end)
    parent = self()
    start_handler = {__MODULE__, :start, make_ref()}
    stop_handler = {__MODULE__, :stop, make_ref()}

    :ok =
      :telemetry.attach(
        start_handler,
        [:alchemy, :entity, :loader, :prepare, :start],
        fn _event, measurements, metadata, _config ->
          send(parent, {:prepare_start, measurements, metadata})
          send(gate, {:hold, self(), metadata.entity_id})

          receive do
            :release -> :ok
          after
            10_000 -> raise "prepare gate was not released"
          end
        end,
        nil
      )

    :ok =
      :telemetry.attach(
        stop_handler,
        [:alchemy, :entity, :loader, :prepare, :stop],
        fn _event, measurements, metadata, _config ->
          send(parent, {:prepare_stop, measurements, metadata})
        end,
        nil
      )

    on_exit(fn ->
      :telemetry.detach(start_handler)
      :telemetry.detach(stop_handler)
    end)

    opts = Keyword.put(opts, :load_cap, 2)
    assert {:ok, ref} = H.loader_trigger(world_id, opts)
    assert {:ok, _loader} = H.await_loader_started(ref)

    assert_receive {:prepare_start, %{count: 1}, first}, 5_000
    assert_prepare(first, world_id, ids)
    assert_receive {:prepare_start, %{count: 1}, second}, 5_000
    assert_prepare(second, world_id, ids)
    refute first.entity_id == second.entity_id

    held = await_held(gate, 2)
    assert first.entity_id in held
    assert second.entity_id in held

    # The gate already holds exactly load_cap prepare-starts. An uncapped
    # loader emits the next start almost immediately, so this window only
    # has to catch that regression. It does not prove a later start cannot
    # happen; releasing the gate is what lets the rest of the pass finish.
    refute_receive {:prepare_start, _measurements, _metadata}, 200

    assert held_ids(gate) == held
    send(gate, :release_all)

    seen = MapSet.new()

    seen =
      Enum.reduce(1..5, seen, fn _, acc ->
        assert_receive {:prepare_stop, %{count: 1}, meta}, 5_000
        assert_prepare(meta, world_id, ids)
        MapSet.put(acc, meta.entity_id)
      end)

    assert MapSet.size(seen) == 5

    for id <- ids, do: assert(:ok = H.await_running(id))
    assert {:ok, listed} = EntitySupervisor.children(world_id)
    assert Enum.sort(listed) == Enum.sort(ids)
  end

  defp assert_prepare(metadata, parent_id, ids) do
    assert Enum.sort(Map.keys(metadata)) == [:entity_id, :parent_id]
    assert metadata.parent_id == parent_id
    assert metadata.entity_id in ids
  end

  defp await_held(gate, count) do
    deadline = System.monotonic_time(:millisecond) + 5_000
    await_held(gate, count, deadline)
  end

  defp await_held(gate, count, deadline) do
    held = held_ids(gate)

    cond do
      MapSet.size(held) == count ->
        held

      System.monotonic_time(:millisecond) >= deadline ->
        flunk("gate held #{inspect(MapSet.to_list(held))}, expected #{count}")

      true ->
        receive do
        after
          10 -> await_held(gate, count, deadline)
        end
    end
  end

  defp held_ids(gate) do
    ref = make_ref()
    send(gate, {:held, self(), ref})
    assert_receive {:held, ^ref, ids}, 1_000
    ids
  end

  defp start_gate do
    spawn_link(fn -> gate_loop(:closed, []) end)
  end

  defp gate_loop(status, waiting) do
    receive do
      {:hold, pid, entity_id} ->
        case status do
          :open ->
            send(pid, :release)
            gate_loop(:open, waiting)

          :closed ->
            gate_loop(:closed, [{pid, entity_id} | waiting])
        end

      {:held, from, ref} ->
        ids = MapSet.new(waiting, fn {_pid, entity_id} -> entity_id end)
        send(from, {:held, ref, ids})
        gate_loop(status, waiting)

      :release_all ->
        Enum.each(waiting, fn {pid, _entity_id} -> send(pid, :release) end)
        gate_loop(:open, [])
    end
  end
end
