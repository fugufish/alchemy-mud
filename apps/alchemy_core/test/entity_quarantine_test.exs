defmodule AlchemyCore.EntityQuarantineTest do
  # S8–S9: quarantine a durable child, skip it on later loads, then clear it.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Alchemy.Event
  alias AlchemyCore.EntityHelpers, as: H
  alias AlchemyCore.EntitySupervisor
  alias AlchemyCore.FixtureEntities.DurableRestartStormEntity
  alias AlchemyCore.TestFixtures.EntityLifecycle, as: Types

  setup do
    context = H.setup_lifecycle!()
    H.attach_lifecycle_telemetry()
    context
  end

  test "S8 a restart storm quarantines a durable child and later loads skip it", %{opts: opts} do
    {world_id, child_id, sibling_id} = quarantine_child!(opts)

    contents = H.contents_pid(H.branch_pid(world_id))
    old_server = EntitySupervisor.whereis(world_id)
    Process.exit(contents, :kill)
    assert is_pid(H.await_new_server(world_id, old_server))
    assert :ok = H.await_loader_pass(world_id, opts, [sibling_id])
    assert EntitySupervisor.whereis(child_id) == nil
    assert EntitySupervisor.children(world_id) == {:ok, [sibling_id]}

    branch = H.branch_pid(world_id)
    monitor = Process.monitor(branch)
    assert :ok = EntitySupervisor.detach(world_id)
    assert_receive {:DOWN, ^monitor, :process, ^branch, _reason}, 5_000
    refute_receive {:entity_telemetry, [:alchemy, :entity, :world, :offline], _meas, _meta}, 200

    assert {:ok, _branch} = H.boot_load(world_id, opts)
    assert :ok = H.await_running(world_id)
    assert :ok = H.await_loader_pass(world_id, opts, [sibling_id])
    assert EntitySupervisor.whereis(child_id) == nil
    assert EntitySupervisor.status(child_id) == :not_found
    assert {:ok, [^sibling_id]} = EntitySupervisor.children(world_id)
  end

  test "S9 clearing quarantine attaches the child on the next rehydration", %{opts: opts} do
    {world_id, child_id, sibling_id} = quarantine_child!(opts)
    DurableRestartStormEntity.allow_init(child_id)
    on_exit(fn -> DurableRestartStormEntity.clear_allow_init(child_id) end)

    assert :ok = H.quarantine_clear(child_id, repo: Alchemy.Repo)
    {measurements, meta} = H.await_telemetry([:alchemy, :entity, :quarantine, :cleared])
    assert measurements == %{count: 1}
    assert meta.entity_id == child_id
    assert meta.parent_id == world_id
    assert Enum.sort(Map.keys(meta)) == [:entity_id, :parent_id]
    assert H.load_snapshot!(child_id, []).quarantined_at == nil

    contents = H.contents_pid(H.branch_pid(world_id))
    old_server = EntitySupervisor.whereis(world_id)
    Process.exit(contents, :kill)
    assert is_pid(H.await_new_server(world_id, old_server))
    assert :ok = H.await_loader_pass(world_id, opts, [child_id, sibling_id])
    assert is_pid(EntitySupervisor.whereis(child_id))
    assert {:ok, ids} = EntitySupervisor.children(world_id)
    assert child_id in ids
  end

  defp quarantine_child!(opts) do
    assert {:ok, world_id} = H.spawn_registered(Types.container_key(), nil, %{}, opts)
    assert {:ok, child_id} = H.spawn_registered(Types.storm_key(), world_id, %{}, opts)

    assert {:ok, sibling_id} =
             H.spawn_registered(Types.actor_key(), world_id, %{health: %{hp: 1}}, opts)

    capture_log(fn ->
      _ = AlchemyCore.EventBus.dispatch(H.event(child_id, :crash, %{crash: :storm}))
      await_quarantine_before_child_failed(child_id, world_id)
    end)

    assert H.load_snapshot!(child_id, []).quarantined_at != nil
    {world_id, child_id, sibling_id}
  end

  defp await_quarantine_before_child_failed(child_id, parent_id) do
    receive do
      {:entity_telemetry, [:alchemy, :entity, :quarantine, :set], measurements, metadata} ->
        assert measurements == %{count: 1}
        assert metadata.entity_id == child_id
        assert metadata.parent_id == parent_id
        assert Map.has_key?(metadata, :reason)

      {:child_failed, ^parent_id, %Event{type: :child_failed}} ->
        flunk("container received :child_failed before quarantine was persisted")
    after
      5_000 ->
        flunk("timed out waiting for [:alchemy, :entity, :quarantine, :set]")
    end

    assert_receive {:child_failed, ^parent_id,
                    %Event{type: :child_failed, payload: %{child_id: ^child_id}}},
                   5_000
  end
end
