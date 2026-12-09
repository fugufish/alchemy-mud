defmodule AlchemyCore.EntityWorldOfflineTest do
  # S12 and S15: one critical offline event when the world gives up or fails to attach.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias AlchemyCore.EntityHelpers, as: H
  alias AlchemyCore.EntitySupervisor

  setup do
    context = H.setup_lifecycle!()
    H.attach_lifecycle_telemetry()
    context
  end

  test "S12 a world branch give-up emits one critical offline event", %{opts: opts} do
    world = H.stored_entity!(:storm, nil)
    H.detach_later(world.id)

    assert {:ok, _branch} = H.boot_load(world.id, opts)
    assert :ok = H.await_running(world.id)
    branch = H.branch_pid(world.id)
    monitor = Process.monitor(branch)

    capture_log(fn ->
      _ = AlchemyCore.EventBus.dispatch(H.event(world.id, :crash, %{crash: :storm}))
      assert_receive {:DOWN, ^monitor, :process, ^branch, {:shutdown, :max_restarts}}, 5_000
    end)

    assert_one_offline(world.id)
    assert EntitySupervisor.whereis(world.id) == nil
    assert is_pid(Process.whereis(AlchemyCore.Supervisor))
    assert is_pid(Process.whereis(EntitySupervisor))
  end

  test "S15 a failed first boot attach emits offline and leaves the app running", %{
    opts: opts
  } do
    world = H.stored_entity!(:boot_fail, nil)
    H.detach_later(world.id)

    assert Application.get_env(:alchemy_core, AlchemyCore.Entity.BootLoader)[:world_id] == nil

    log =
      capture_log(fn ->
        assert {:ok, boot} =
                 H.boot_start(
                   world_id: world.id,
                   repo: Alchemy.Repo,
                   registry: opts[:registry],
                   name: nil
                 )

        # Unlinked so the test process's :shutdown exit cannot kill it while
        # cleanup is stopping it; cleanup alone stops it.
        Process.unlink(boot)
        on_exit(fn -> stop_boot_loader(boot) end)

        assert Process.alive?(boot)
        assert_one_offline(world.id)
      end)

    assert log =~ world.id
    assert is_pid(Process.whereis(AlchemyCore.Supervisor))
    assert Process.alive?(Process.whereis(EntitySupervisor))
    assert EntitySupervisor.whereis(world.id) == nil
  end

  defp stop_boot_loader(boot) do
    ref = Process.monitor(boot)

    try do
      GenServer.stop(boot)
    catch
      :exit, _already_gone -> :ok
    end

    receive do
      {:DOWN, ^ref, :process, ^boot, _reason} -> :ok
    after
      5_000 -> flunk("BootLoader #{inspect(boot)} did not stop")
    end
  end

  # Matches only this world's event, so another BootLoader's alert cannot
  # satisfy or break the assertion.
  defp assert_one_offline(entity_id) do
    receive do
      {:entity_telemetry, [:alchemy, :entity, :world, :offline], measurements,
       %{entity_id: ^entity_id} = meta} ->
        assert measurements == %{count: 1}
        assert meta.entity_id == entity_id
        assert meta.severity == :critical
        assert Map.has_key?(meta, :reason)
    after
      5_000 -> flunk("timed out waiting for [:alchemy, :entity, :world, :offline]")
    end

    refute_receive {:entity_telemetry, [:alchemy, :entity, :world, :offline], _,
                    %{entity_id: ^entity_id}},
                   200
  end
end
