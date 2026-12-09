defmodule AlchemyCore.EntityQuarantineExemptionTest.StubRepo do
  # Fails reads the way the configured mode asks while passing quarantine
  # writes to the real repo, so a wrongly attempted quarantine would land.
  @key {__MODULE__, :config}

  def configure(test_pid, mode), do: :persistent_term.put(@key, {test_pid, mode})
  def reset, do: :persistent_term.erase(@key)

  def query(sql, params) do
    {test_pid, mode} = :persistent_term.get(@key)

    cond do
      String.contains?(sql, "UPDATE entities SET quarantined_at") ->
        Alchemy.Repo.query(sql, params)

      String.contains?(sql, "WHERE parent_id =") ->
        send(test_pid, {:stub_children_of, hd(params)})
        if mode == :db, do: down(), else: Alchemy.Repo.query(sql, params)

      mode == :db ->
        down()

      String.contains?(sql, "FROM entity_components") ->
        {:ok, %{rows: [["bogus_component", 1, "{}"]], num_rows: 1}}

      true ->
        Alchemy.Repo.query(sql, params)
    end
  end

  defp down, do: {:error, %DBConnection.ConnectionError{message: "stub repo down"}}
end

defmodule AlchemyCore.EntityQuarantineExemptionTest do
  # Store-failure give-ups are not quarantined, and world offline alerts fire
  # only for real losses.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Alchemy.Event
  alias AlchemyCore.Entity.{BootLoader, Quarantine, Store}
  alias AlchemyCore.EntityHelpers, as: H
  alias AlchemyCore.EntityQuarantineExemptionTest.StubRepo
  alias AlchemyCore.EntitySupervisor
  alias AlchemyCore.FixtureEntities.DurableRestartStormEntity
  alias AlchemyCore.TestFixtures.EntityLifecycle, as: Types

  @offline [:alchemy, :entity, :world, :offline]

  setup do
    context = H.setup_lifecycle!()
    H.attach_lifecycle_telemetry()
    on_exit(&StubRepo.reset/0)
    context
  end

  describe "store failure predicate" do
    test "recognises DB and schema load failures wrapped in Branch start reasons" do
      db = {:db, %DBConnection.ConnectionError{message: "down"}}
      schema = %Store.Error{entity_id: "e", key: :health, reason: :future_schema}

      for reason <- [
            {:start_failed, db},
            {:start_failed, schema},
            {:start_failed, {:error, db}},
            {:start_failed, {:error, schema}}
          ] do
        assert Quarantine.store_failure?(reason), inspect(reason)
      end

      assert Quarantine.db_failure?({:start_failed, db})
      assert Quarantine.db_failure?({:start_failed, {:error, db}})
      refute Quarantine.db_failure?({:start_failed, schema})
      refute Quarantine.db_failure?({:start_failed, {:error, schema}})
      refute Quarantine.store_failure?(:storm)
      refute Quarantine.store_failure?({:start_failed, :storm})
    end
  end

  describe "store failure give-ups" do
    test "a {:db, _} reload give-up is not quarantined and schedules a load pass", %{opts: opts} do
      {world_id, child_id} = give_up_with(:db, opts)

      assert_receive {:stub_children_of, ^world_id}, 5_000
      refute_quarantined(child_id)
    end

    test "a Store.Error reload give-up is not quarantined and schedules no load", %{opts: opts} do
      {world_id, child_id} = give_up_with(:schema, opts)

      refute_receive {:stub_children_of, _}, 1_000
      refute_quarantined(child_id)
      assert {:ok, []} = EntitySupervisor.children(world_id)
    end
  end

  describe "world offline" do
    test "losing EntitySupervisor emits offline exactly once", %{opts: opts} do
      world = H.stored_entity!(:container, nil)
      boot = start_boot_loader!(world.id, opts)
      assert :ok = H.await_running(world.id)
      _ = :sys.get_state(boot)

      supervisor = Process.whereis(EntitySupervisor)

      capture_log(fn ->
        Process.exit(supervisor, :kill)
        assert_one_offline(world.id)
      end)

      await_new_supervisor(supervisor)
      assert Process.alive?(boot)
    end

    test "an explicit detach of a boot-loaded world emits no offline", %{opts: opts} do
      world = H.stored_entity!(:container, nil)
      H.detach_later(world.id)

      assert {:ok, _branch} = H.boot_load(world.id, opts)
      assert :ok = H.await_running(world.id)
      assert :ok = EntitySupervisor.detach(world.id)

      refute_offline(world.id)
    end

    test "an explicit detach emits no offline from a separately started BootLoader", %{
      opts: opts
    } do
      world = H.stored_entity!(:container, nil)
      boot = start_boot_loader!(world.id, opts)
      assert :ok = H.await_running(world.id)
      _ = :sys.get_state(boot)

      assert :ok = EntitySupervisor.detach(world.id)

      refute_offline(world.id)
      assert Process.alive?(boot)
    end

    test "a repeat load of a live world returns its Branch without a DB read", %{opts: opts} do
      world = H.stored_entity!(:container, nil)
      H.detach_later(world.id)

      assert {:ok, branch} = H.boot_load(world.id, opts)
      assert :ok = H.await_running(world.id)

      StubRepo.configure(self(), :db)

      log =
        capture_log(fn ->
          assert {:ok, ^branch} =
                   H.boot_load(world.id, repo: StubRepo, registry: opts[:registry])
        end)

      refute log =~ "failed to attach"
      refute_offline(world.id)
      assert H.branch_pid(world.id) == branch
    end
  end

  # Attaches a storm child under a fresh container with a stubbed repo, then
  # kills its Server so the next incarnation's reload fails and the Branch
  # (max_restarts 1) gives up with that Store failure.
  defp give_up_with(mode, opts) do
    StubRepo.configure(self(), mode)
    assert {:ok, world_id} = H.spawn_registered(Types.container_key(), nil, %{}, opts)
    child = H.stored_entity!(:storm, world_id)
    snapshot = H.load_snapshot!(child.id, [])
    attach_gave_up(child.id)

    assert {:ok, _branch} =
             EntitySupervisor.attach(
               child.id,
               DurableRestartStormEntity,
               %{
                 id: child.id,
                 type: Types.storm_key(),
                 components: snapshot.components,
                 parent: world_id
               },
               parent: world_id,
               durable: true,
               repo: StubRepo,
               registry: opts[:registry],
               origin: :stored,
               snapshot: snapshot,
               container: false,
               max_restarts: 1,
               max_seconds: 60
             )

    assert :ok = H.await_running(child.id)
    server = EntitySupervisor.whereis(child.id)
    child_id = child.id

    capture_log(fn ->
      Process.exit(server, :kill)
      assert_receive {:gave_up, ^child_id, {:start_failed, _reason}}, 5_000

      assert_receive {:child_failed, ^world_id,
                      %Event{type: :child_failed, payload: %{child_id: ^child_id}}},
                     5_000
    end)

    {world_id, child_id}
  end

  defp attach_gave_up(child_id) do
    handler = {__MODULE__, make_ref()}
    test_pid = self()

    :ok =
      :telemetry.attach(
        handler,
        [:alchemy, :entity, :child, :gave_up],
        fn _event, _measurements, meta, _config ->
          if meta.entity_id == child_id, do: send(test_pid, {:gave_up, child_id, meta.reason})
        end,
        nil
      )

    on_exit(fn -> :telemetry.detach(handler) end)
  end

  defp refute_quarantined(child_id) do
    refute_receive {:entity_telemetry, [:alchemy, :entity, :quarantine, :set], _,
                    %{entity_id: ^child_id}},
                   200

    assert H.load_snapshot!(child_id, []).quarantined_at == nil
  end

  defp start_boot_loader!(world_id, opts) do
    H.detach_later(world_id)

    {:ok, boot} =
      BootLoader.start_link(
        world_id: world_id,
        repo: Alchemy.Repo,
        registry: opts[:registry],
        name: nil
      )

    # start_link links the BootLoader to this test process, which ExUnit exits
    # with :shutdown before on_exit runs; the link would then kill it while
    # cleanup checks it. Unlink so cleanup alone stops it, before the Sandbox
    # owner goes away.
    Process.unlink(boot)
    on_exit(fn -> stop_boot_loader(boot) end)
    boot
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

  # Matches this world's events only, so an alert from another BootLoader
  # cannot satisfy or break the assertion.
  defp assert_one_offline(entity_id) do
    receive do
      {:entity_telemetry, @offline, measurements, %{entity_id: ^entity_id} = meta} ->
        assert measurements == %{count: 1}
        assert meta.severity == :critical
        assert Map.has_key?(meta, :reason)
    after
      5_000 -> flunk("timed out waiting for world #{entity_id} offline")
    end

    refute_receive {:entity_telemetry, @offline, _, %{entity_id: ^entity_id}}, 300
  end

  defp refute_offline(entity_id) do
    refute_receive {:entity_telemetry, @offline, _, %{entity_id: ^entity_id}}, 300
  end

  defp await_new_supervisor(old, attempts \\ 100) do
    case Process.whereis(EntitySupervisor) do
      pid when is_pid(pid) and pid != old ->
        :ok

      _ when attempts > 0 ->
        Process.sleep(20)
        await_new_supervisor(old, attempts - 1)

      _ ->
        flunk("EntitySupervisor was not restarted")
    end
  end
end
