defmodule AlchemyCore.EntityRestartRecoveryTest do
  # S1–S2: a restarted durable server keeps the last successful flush only.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Alchemy.Entity.Components
  alias AlchemyCore.ComponentFixtures.{Focus, Health}
  alias AlchemyCore.EntityHelpers, as: H
  alias AlchemyCore.EntitySupervisor
  alias AlchemyCore.TestFixtures.EntityLifecycle, as: Types

  setup do
    H.setup_lifecycle!()
  end

  test "S1 a restarted server keeps the last flushed durable component", %{opts: opts} do
    assert {:ok, id} = H.spawn_registered(Types.actor_key(), nil, %{health: %{hp: 1}}, opts)
    put!(id, Health, %{hp: 9})
    server = EntitySupervisor.whereis(id)

    assert {:ok, snapshot} = H.flush(server)
    assert Components.state(snapshot.components)[:health] == %{hp: 9}
    assert H.dirty(server) == MapSet.new()
    assert loaded_state(id)[:health] == %{hp: 9}

    capture_log(fn ->
      _ = AlchemyCore.EventBus.dispatch(H.event(id, :crash, %{crash: :boom}))
    end)

    assert is_pid(H.await_new_server(id, server))
    assert H.component_state(id)[:health] == %{hp: 9}
    assert loaded_state(id)[:health] == %{hp: 9}
  end

  test "S2 a hard kill drops edits made after the last flushed snapshot", %{opts: opts} do
    assert {:ok, id} = H.spawn_registered(Types.actor_key(), nil, %{health: %{hp: 1}}, opts)
    put!(id, Health, %{hp: 9})
    server = EntitySupervisor.whereis(id)

    assert {:ok, _snapshot} = H.flush(server)
    assert loaded_state(id)[:health] == %{hp: 9}
    assert :ok = H.pause_flush(server)

    put!(id, Focus, %{points: 4})
    assert H.component_state(id)[:focus] == %{points: 4}

    capture_log(fn ->
      Process.exit(server, :kill)
    end)

    assert is_pid(H.await_new_server(id, server))
    state = H.component_state(id)
    assert state[:health] == %{hp: 9}
    refute Map.has_key?(state, :focus)

    loaded = loaded_state(id)
    assert loaded[:health] == %{hp: 9}
    refute Map.has_key?(loaded, :focus)
  end

  defp put!(id, module, data) do
    assert {:ok, _event, _results} =
             AlchemyCore.EventBus.dispatch(H.event(id, :edit, %{put: module, data: data}))
  end

  defp loaded_state(id) do
    snapshot = H.load_snapshot!(id, [Health, Focus])
    Components.state(snapshot.components)
  end
end
