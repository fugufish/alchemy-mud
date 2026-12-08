defmodule AlchemyCore.EntityIndexTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.ComponentFixtures.Health
  alias AlchemyCore.EntityHelpers, as: H
  alias AlchemyCore.EntitySupervisor
  alias AlchemyCore.IndexFixtures.{ContainerEntity, DroppingSpawnEntity, IndexedEntity, Mana}

  @index AlchemyCore.Entity.Index

  defp attach(components, opts \\ []) do
    id = H.unique_id(:indexed)
    H.attach!(id, IndexedEntity, %{components: components}, opts)
    assert {:ok, _, [{{:entity, ^id}, _} | _]} = read(id)
    id
  end

  defp read(id), do: AlchemyCore.EventBus.dispatch(H.event(id, :read, %{op: :read}))
  defp query(key), do: apply(@index, :with_component, [key])
  defp children(id), do: apply(@index, :children_of, [id])
  defp owner(id), do: apply(@index, :owner, [id])
  defp status(id), do: EntitySupervisor.status(id)

  defp eventually(fun, timeout \\ 5_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    poll(fun, deadline)
  end

  defp poll(fun, deadline) do
    if fun.() do
      :ok
    else
      if System.monotonic_time(:millisecond) >= deadline, do: flunk("condition did not settle")

      receive do
      after
        10 -> poll(fun, deadline)
      end
    end
  end

  test "S1 query returns exactly live entities with health" do
    first = attach([{Health, %{hp: 10}}])
    _none = attach([])
    later = attach([])

    assert {:ok, _, _} =
             AlchemyCore.EventBus.dispatch(
               H.event(later, :put, %{op: :put, module: Health, data: %{hp: 5}})
             )

    assert MapSet.new(query(:health)) == MapSet.new([first, later])
  end

  test "S2 multi-component query is an intersection and an unknown key is empty" do
    _health = attach([{Health, %{hp: 1}}])
    _mana = attach([{Mana, %{points: 1}}])
    both = attach([{Health, %{hp: 1}}, {Mana, %{points: 1}}])
    _neither = attach([])
    assert MapSet.new(apply(@index, :with_components, [[:health, :mana]])) == MapSet.new([both])
    assert query(:unknown_component) == []
  end

  test "S3 deletion and re-addition update membership after each entity round trip" do
    id = attach([{Health, %{hp: 10}}])
    assert id in query(:health)

    assert {:ok, _, _} =
             AlchemyCore.EventBus.dispatch(H.event(id, :delete, %{op: :delete, module: Health}))

    refute id in query(:health)

    assert {:ok, _, _} =
             AlchemyCore.EventBus.dispatch(
               H.event(id, :put, %{op: :put, module: Health, data: %{hp: 11}})
             )

    assert id in query(:health)
  end

  test "S4 detaching one child immediately leaves exactly the other ready child" do
    parent = H.unique_id(:container)
    H.attach!(parent, ContainerEntity, %{components: []})
    gone = attach([], parent: parent)
    kept = attach([], parent: parent)
    assert MapSet.new(children(parent)) == MapSet.new([gone, kept])
    assert :ok = EntitySupervisor.detach(gone)
    assert children(parent) == [kept]
  end

  test "S5 normal detach immediately removes component and parent membership" do
    parent = H.unique_id(:container)
    H.attach!(parent, ContainerEntity, %{components: []})
    id = attach([{Health, %{hp: 10}}], parent: parent)
    assert id in query(:health)
    assert id in children(parent)
    assert :ok = EntitySupervisor.detach(id)
    refute id in query(:health)
    refute id in children(parent)
  end

  test "S6 exhausted restart budget removes rows and fresh attach restores them" do
    id = attach([{Health, %{hp: 10}}], max_restarts: 0)
    assert id in query(:health)
    assert is_pid(owner(id))

    assert {:error, reason} = AlchemyCore.EventBus.dispatch(H.event(id, :crash, %{op: :crash}))
    assert reason in [:entity_restarting, :entity_not_found]

    eventually(fn -> status(id) == :not_found and owner(id) == nil end)
    refute id in query(:health)
    H.attach!(id, IndexedEntity, %{components: [{Health, %{hp: 10}}]}, max_restarts: 0)
    H.await_running(id)
    assert id in query(:health)
    assert is_pid(owner(id))
  end

  test "S6 restart registers the new server incarnation" do
    id = attach([{Health, %{hp: 10}}])
    old = owner(id)
    assert is_pid(old) and id in query(:health)

    assert {:error, :entity_restarting} =
             AlchemyCore.EventBus.dispatch(H.event(id, :crash, %{op: :crash}))

    new = H.await_new_server(id, old)
    H.await_running(id)
    eventually(fn -> owner(id) == new end)
    assert id in query(:health)
  end

  test "S9 concurrent attaches, exits and queries never retain confirmed exits" do
    ids = for _ <- 1..50, do: H.unique_id(:concurrent)
    Enum.each(ids, fn id -> on_exit(fn -> EntitySupervisor.detach(id) end) end)
    {detach_ids, rest} = ids |> Enum.shuffle() |> Enum.split(15)
    {kill_ids, kept} = Enum.split(rest, 15)
    detach_set = MapSet.new(detach_ids)
    kill_set = MapSet.new(kill_ids)
    sampler = Task.async(fn -> sample_until_stopped([]) end)

    confirmed =
      ids
      |> Task.async_stream(
        fn id ->
          {:ok, _} =
            EntitySupervisor.attach(id, IndexedEntity, %{components: [{Health, %{hp: 1}}]},
              max_restarts: 0
            )

          # Registration and an observed row precede any exit. Each worker
          # confirms its own exit while other workers are still attaching.
          server = owner(id)
          assert is_pid(server) and id in query(:health)

          cond do
            MapSet.member?(detach_set, id) ->
              assert :ok = EntitySupervisor.detach(id)
              confirm_exit(id)

            MapSet.member?(kill_set, id) ->
              Process.exit(server, :kill)
              confirm_exit(id)

            true ->
              nil
          end
        end,
        max_concurrency: 8,
        ordered: false,
        timeout: 10_000
      )
      |> Enum.flat_map(fn
        {:ok, nil} -> []
        {:ok, exit} -> [exit]
        {:exit, reason} -> exit(reason)
      end)

    send(sampler.pid, :stop)
    samples = Task.await(sampler, 10_000)

    assert length(confirmed) == length(detach_ids) + length(kill_ids)

    for {id, confirmed_at} <- confirmed do
      later = for {at, result} <- samples, at > confirmed_at, do: result
      assert later != [], "no sample was taken after #{inspect(id)} confirmed its exit"

      for result <- later do
        refute id in result
      end
    end

    expected = ids |> Enum.filter(&(status(&1) == :running)) |> MapSet.new()
    assert expected == MapSet.new(kept)
    assert MapSet.new(query(:health)) == expected
  end

  defp confirm_exit(id) do
    eventually(fn -> status(id) == :not_found and owner(id) == nil end)
    {id, System.monotonic_time()}
  end

  # Samples until told to stop, then takes one last sample so every exit
  # confirmed before the stop is compared against at least one later sample.
  defp sample_until_stopped(samples) do
    receive do
      :stop -> Enum.reverse([sample() | samples])
    after
      1 -> sample_until_stopped([sample() | samples])
    end
  end

  defp sample, do: {System.monotonic_time(), query(:health)}

  test "S10 query and ETS rows contain membership only" do
    id = attach([{Health, %{hp: 10}}])
    assert query(:health) == [id]
    rows = :ets.tab2list(apply(@index, :membership_table, []))
    assert rows != []

    assert Enum.all?(rows, fn
             {{:component, _key, _id}} -> true
             {{:parent, _parent, _child}} -> true
             {{:entity, _id, {:component, _key}}} -> true
             {{:entity, _id, {:parent, _parent}}} -> true
             _ -> false
           end)

    refute inspect(rows) =~ "hp: 10"
  end

  test "a component write survives missing index tables and re-registers after recovery" do
    id = attach([])
    server = owner(id)
    supervisor = AlchemyCore.Entity.IndexSupervisor

    assert :ok = Supervisor.terminate_child(supervisor, AlchemyCore.Entity.Index)

    try do
      assert :ok = Supervisor.terminate_child(supervisor, AlchemyCore.Entity.Index.Tables)

      assert {:ok, _, _} =
               AlchemyCore.EventBus.dispatch(
                 H.event(id, :put, %{op: :put, module: Health, data: %{hp: 10}})
               )

      assert Process.alive?(server)
      assert status(id) == :running
      assert query(:health) == []
      assert owner(id) == nil
    after
      assert {:ok, _} = Supervisor.restart_child(supervisor, AlchemyCore.Entity.Index.Tables)
      assert {:ok, _} = Supervisor.restart_child(supervisor, AlchemyCore.Entity.Index)
    end

    eventually(fn -> owner(id) == server and id in query(:health) end)
  end

  test "writes before index re-registration cannot leave unowned rows" do
    survivor = attach([{Health, %{hp: 10}}])
    survivor_server = owner(survivor)
    doomed = attach([], max_restarts: 0)
    doomed_server = owner(doomed)
    supervisor = AlchemyCore.Entity.IndexSupervisor

    assert :ok = Supervisor.terminate_child(supervisor, AlchemyCore.Entity.Index)

    try do
      assert :ok = Supervisor.terminate_child(supervisor, AlchemyCore.Entity.Index.Tables)
      assert {:ok, _} = Supervisor.restart_child(supervisor, AlchemyCore.Entity.Index.Tables)

      assert {:ok, _, _} =
               AlchemyCore.EventBus.dispatch(
                 H.event(survivor, :put, %{op: :put, module: Mana, data: %{points: 5}})
               )

      assert {:ok, _, _} =
               AlchemyCore.EventBus.dispatch(
                 H.event(doomed, :put, %{op: :put, module: Health, data: %{hp: 5}})
               )

      assert Process.alive?(survivor_server)
      assert query(:health) == []
      assert query(:mana) == []

      Process.exit(doomed_server, :kill)
      eventually(fn -> status(doomed) == :not_found end)
    after
      if Process.whereis(AlchemyCore.Entity.Index.Tables) == nil do
        assert {:ok, _} = Supervisor.restart_child(supervisor, AlchemyCore.Entity.Index.Tables)
      end

      assert {:ok, _} = Supervisor.restart_child(supervisor, AlchemyCore.Entity.Index)
    end

    eventually(fn ->
      owner(survivor) == survivor_server and survivor in query(:health) and
        survivor in query(:mana)
    end)

    assert owner(doomed) == nil
    refute doomed in query(:health)
  end

  @tag :requires_t44
  test "S1 spawned component is indexed without plugin tracking" do
    {table, type_key} = spawn_registry()

    assert {:ok, id} =
             apply(Alchemy.Entity.Spawn, :spawn, [
               type_key,
               nil,
               %{health: %{hp: 10}},
               [registry: table, repo: Alchemy.Repo]
             ])

    on_exit(fn -> EntitySupervisor.detach(id) end)
    H.await_running(id)
    assert id in query(:health)
  end

  @tag :requires_t44
  test "S1 init deletion overrides seeded spawned component" do
    {table, type_key} = spawn_registry()
    registration = :ets.lookup_element(table, {:entity_types, type_key}, 2)
    dropped_key = {:index_fixture, :dropping_health}

    true =
      :ets.insert(
        table,
        {{:entity_types, dropped_key},
         %{registration | key: dropped_key, module: DroppingSpawnEntity}}
      )

    assert {:ok, id} =
             apply(Alchemy.Entity.Spawn, :spawn, [
               dropped_key,
               nil,
               %{health: %{hp: 10}},
               [registry: table, repo: Alchemy.Repo]
             ])

    on_exit(fn -> EntitySupervisor.detach(id) end)
    H.await_running(id)
    refute id in query(:health)
  end

  defp spawn_registry do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Alchemy.Repo)
    AlchemyCore.TestFixtures.load([:entity_valid])

    assert {:ok, snapshot} =
             apply(AlchemyCore.PluginLoader, :load, [
               [AlchemyCore.TestFixtures.app(:entity_valid)]
             ])

    table = :"t45_spawn_registry_#{System.unique_integer([:positive])}"
    :ets.new(table, [:named_table, :set, :public])

    for registration <- snapshot.registrations do
      true = :ets.insert(table, {{registration.type, registration.key}, registration})
    end

    {table, apply(AlchemyCore.TestFixtures.module(:entity_valid), :transient_key, [])}
  end
end
