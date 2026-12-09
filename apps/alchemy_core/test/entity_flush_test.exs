defmodule AlchemyCore.EntityFlushTest do
  # S3–S5 and S14: durable flush, detach flush, immediate save, and atomic failure.
  use ExUnit.Case, async: false

  alias Alchemy.Entity.Components
  alias Alchemy.Event
  alias AlchemyCore.ComponentFixtures.{Aura, Focus, Health, Poison}
  alias AlchemyCore.EntityHelpers, as: H
  alias AlchemyCore.EntitySupervisor
  alias AlchemyCore.TestFixtures.EntityLifecycle, as: Types

  setup do
    context = H.setup_lifecycle!()

    assert Application.get_env(:alchemy_core, AlchemyCore.Entity.Server)[:flush_interval_ms] ==
             5_000

    context
  end

  test "S3 flush persists durable components and drops transient ones", %{opts: opts} do
    assert {:ok, id} =
             H.spawn_registered(
               Types.actor_key(),
               nil,
               %{health: %{hp: 1}, aura: %{name: "dim"}},
               opts
             )

    put!(id, Health, %{hp: 6})
    put!(id, Aura, %{name: "bright"})
    server = EntitySupervisor.whereis(id)

    assert {:ok, _snapshot} = H.flush(server)
    assert H.dirty(server) == MapSet.new()
    assert H.component_json(id, "health") == %{"hp" => 6}
    assert H.component_json(id, "aura") == nil

    state = Components.state(H.load_snapshot!(id, [Health, Aura, Focus]).components)
    assert state[:health] == %{hp: 6}
    refute Map.has_key?(state, :aura)
  end

  test "S4 a normal detach flushes dirty durable components", %{opts: opts} do
    assert {:ok, id} = H.spawn_registered(Types.actor_key(), nil, %{health: %{hp: 1}}, opts)
    assert :ok = H.pause_flush(EntitySupervisor.whereis(id))
    put!(id, Health, %{hp: 8})
    put!(id, Focus, %{points: 3})

    dirty = Components.dirty(H.live_components(id))
    assert MapSet.member?(dirty, :health)
    assert MapSet.member?(dirty, :focus)

    assert :ok = EntitySupervisor.detach(id)

    state = Components.state(H.load_snapshot!(id, [Health, Focus]).components)
    assert state[:health] == %{hp: 8}
    assert state[:focus] == %{points: 3}
    assert H.component_json(id, "health") == %{"hp" => 8}
    assert H.component_json(id, "focus") == %{"points" => 3}
  end

  test "S5 dispatch_and_save commits before it returns", %{opts: opts} do
    assert {:ok, id} = H.spawn_registered(Types.actor_key(), nil, %{health: %{hp: 1}}, opts)
    server = EntitySupervisor.whereis(id)
    {:ok, event} = save_event(id, Health, %{hp: 15})
    parent = self()

    reader =
      spawn_link(fn ->
        receive do
          :read ->
            snapshot = H.load_snapshot!(id, [Health])
            send(parent, {:row, Components.state(snapshot.components)[:health]})
        end
      end)

    assert {:ok, _} = H.dispatch_and_save(server, event)
    send(reader, :read)
    assert_receive {:row, %{hp: 15}}, 5_000
    assert H.dirty(server) == MapSet.new()
  end

  test "S14 a failed flush leaves component rows and lock_version unchanged", %{opts: opts} do
    assert {:ok, id} = H.spawn_registered(Types.actor_key(), nil, %{health: %{hp: 1}}, opts)
    version = H.lock_version!(id)
    assert H.component_json(id, "health") == %{"hp" => 1}

    put!(id, Health, %{hp: 99})
    put!(id, Poison, %{})
    server = EntitySupervisor.whereis(id)

    assert {:error, {:encode, :poison, _}} = H.flush(server)
    assert H.lock_version!(id) == version
    assert H.component_json(id, "health") == %{"hp" => 1}
    assert H.component_json(id, "poison") == nil
    assert MapSet.member?(H.dirty(server), :health)
    assert MapSet.member?(H.dirty(server), :poison)
  end

  defp put!(id, module, data) do
    assert {:ok, _event, _results} =
             AlchemyCore.EventBus.dispatch(H.event(id, :edit, %{put: module, data: data}))
  end

  defp save_event(id, module, data) do
    Event.new(%{
      type: :entity_fixture,
      schema_version: 1,
      source: {:system, :test},
      target: {:entity, id},
      payload: %{label: :edit, put: module, data: data}
    })
  end
end
