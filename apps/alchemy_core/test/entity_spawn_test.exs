defmodule AlchemyCore.EntitySpawnTest do
  # Spawn is called through Alchemy.Entity.Spawn.spawn/4 with an injected
  # registry table and repo; it is resolved at runtime.
  use ExUnit.Case, async: false

  alias Alchemy.Entity.Components
  alias AlchemyCore.EntityHelpers, as: H
  alias AlchemyCore.{EntitySupervisor, TestFixtures}

  @valid TestFixtures.module(:entity_valid)
  @uuid_v7 ~r/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/

  setup do
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(Alchemy.Repo, shared: true)

    on_exit(fn ->
      if Process.alive?(owner), do: Ecto.Adapters.SQL.Sandbox.stop_owner(owner)
    end)

    TestFixtures.load([:entity_valid])

    assert {:ok, snapshot} =
             apply(AlchemyCore.PluginLoader, :load, [[TestFixtures.app(:entity_valid)]])

    # Owned by the test process, so the table goes when the test ends.
    table = :"t44_spawn_registry_#{System.unique_integer([:positive])}"
    :ets.new(table, [:named_table, :set, :public])

    for registration <- snapshot.registrations do
      true = :ets.insert(table, {{registration.type, registration.key}, registration})
    end

    %{opts: [registry: table, repo: Alchemy.Repo]}
  end

  defp spawn_entity(type_key, parent, components, opts) do
    spawn_module = Module.concat(["Alchemy", "Entity", "Spawn"])
    result = apply(spawn_module, :spawn, [type_key, parent, components, opts])

    with {:ok, id} <- result do
      ExUnit.Callbacks.on_exit(fn -> EntitySupervisor.detach(id) end)
    end

    result
  end

  defp count(table) do
    %{rows: [[count]]} = Alchemy.Repo.query!("SELECT count(*) FROM #{table}")
    count
  end

  defp rows(sql, id) do
    %{rows: rows} = Alchemy.Repo.query!(sql, [id])
    rows
  end

  defp nothing_written_or_attached(fun) do
    entities = count("entities")
    components = count("entity_components")
    children = DynamicSupervisor.which_children(EntitySupervisor)

    result = fun.()

    assert count("entities") == entities
    assert count("entity_components") == components
    assert DynamicSupervisor.which_children(EntitySupervisor) == children
    result
  end

  defp live_components(id) do
    pid = EntitySupervisor.whereis(id)
    assert is_pid(pid)
    assert EntitySupervisor.status(id) == :running
    assert [{^pid, _}] = Registry.lookup(AlchemyCore.Registry, {AlchemyCore.Entity, id})

    entity_state = :sys.get_state(pid).entity_state
    assert entity_state.id == id
    assert entity_state.parent == nil
    assert %Components{} = entity_state.components
    {entity_state, Components.state(entity_state.components)}
  end

  test "S12 public spawn API uses the production registry" do
    type_key = {:t44, :unregistered_public_spawn}

    assert {:module, Alchemy.Entity} = Code.ensure_loaded(Alchemy.Entity)
    assert function_exported?(Alchemy.Entity, :spawn, 3)

    assert {:error, {:unknown_entity_type, ^type_key}} =
             Alchemy.Entity.spawn(type_key, nil, %{})
  end

  test "S12 a durable type spawns live, persisted, with its default components", %{opts: opts} do
    type_key = @valid.durable_key()

    assert {:ok, id} = spawn_entity(type_key, nil, %{health: %{hp: 10}}, opts)
    assert is_binary(id) and id =~ @uuid_v7

    {entity_state, state} = live_components(id)
    assert entity_state.type == type_key
    assert state == %{health: %{hp: 10}}

    assert {:ok, _event, [{{:entity, ^id}, {:spawned, :ping}} | _]} =
             AlchemyCore.EventBus.dispatch(H.event(id, :ping))

    assert [["durable_thing", "entity_valid", nil]] =
             rows(
               "SELECT type, owner_plugin, parent_id::text FROM entities WHERE id = $1::text::uuid",
               id
             )

    assert [["health", 1, data_text]] =
             rows(
               """
               SELECT key, schema_version, data::text FROM entity_components
               WHERE entity_id = $1::text::uuid ORDER BY key
               """,
               id
             )

    assert JSON.decode!(data_text) == %{"hp" => 10}
  end

  test "S12 supplied components merge over the type's defaults", %{opts: opts} do
    type_key = @valid.durable_key()
    supplied = %{health: %{hp: 7}, aura: %{name: "bright"}}

    assert {:ok, id} = spawn_entity(type_key, nil, supplied, opts)
    {_entity_state, state} = live_components(id)
    assert state == %{health: %{hp: 7}, aura: %{name: "bright"}}

    # Only durable components of a durable type are written.
    assert [["health"]] =
             rows("SELECT key FROM entity_components WHERE entity_id = $1::text::uuid", id)
  end

  test "S13 a transient type runs but writes no rows", %{opts: opts} do
    type_key = @valid.transient_key()
    entities = count("entities")
    components = count("entity_components")

    # :health is a durable component; the transient type still writes nothing.
    assert {:ok, id} = spawn_entity(type_key, nil, %{health: %{hp: 5}}, opts)
    assert is_binary(id) and id =~ @uuid_v7
    assert EntitySupervisor.status(id) == :running

    {entity_state, state} = live_components(id)
    assert entity_state.type == type_key
    assert state == %{health: %{hp: 5}}

    assert [] = rows("SELECT id FROM entities WHERE id = $1::text::uuid", id)
    assert [] = rows("SELECT key FROM entity_components WHERE entity_id = $1::text::uuid", id)
    assert count("entities") == entities
    assert count("entity_components") == components
  end

  test "S14 an unregistered type is an error and creates nothing", %{opts: opts} do
    assert {:error, {:unknown_entity_type, :unknown_type}} =
             nothing_written_or_attached(fn ->
               spawn_entity(:unknown_type, nil, %{}, opts)
             end)

    unregistered = {:entity_valid, :nope}

    assert {:error, {:unknown_entity_type, ^unregistered}} =
             nothing_written_or_attached(fn ->
               spawn_entity(unregistered, nil, %{}, opts)
             end)
  end

  test "S14 an unregistered supplied component is an error and creates nothing", %{opts: opts} do
    type_key = @valid.durable_key()

    assert {:error, {:unknown_component, ^type_key, :nope}} =
             nothing_written_or_attached(fn ->
               spawn_entity(type_key, nil, %{health: %{hp: 3}, nope: %{}}, opts)
             end)
  end

  test "S15 a component cast failure is an error and creates nothing", %{opts: opts} do
    type_key = @valid.durable_key()

    assert {:error, {:component_cast, :health, :invalid}} =
             nothing_written_or_attached(fn ->
               spawn_entity(type_key, nil, %{health: %{hp: -1}}, opts)
             end)

    # A default component without supplied data is cast from %{}.
    assert {:error, {:component_cast, :health, :missing_hp}} =
             nothing_written_or_attached(fn ->
               spawn_entity(type_key, nil, %{}, opts)
             end)
  end

  test "a durable child rejects a live transient container before writing a row", %{opts: opts} do
    parent_id = AlchemyCore.Entity.Id.generate()

    assert {:ok, _pid} =
             EntitySupervisor.attach(
               parent_id,
               AlchemyCore.FixtureEntities.SpawnEntity,
               %{id: parent_id, parent: nil, components: Components.new()},
               container: true
             )

    on_exit(fn -> EntitySupervisor.detach(parent_id) end)

    entities = count("entities")
    branches = DynamicSupervisor.which_children(EntitySupervisor)

    assert {:error, {:parent_not_persisted, ^parent_id}} =
             spawn_entity(@valid.durable_key(), parent_id, %{health: %{hp: 10}}, opts)

    assert count("entities") == entities
    assert DynamicSupervisor.which_children(EntitySupervisor) == branches
    assert {:ok, []} = EntitySupervisor.children(parent_id)
  end

  test "a durable child is persisted and attached under a durable container", %{opts: opts} do
    assert {:ok, parent_id} = spawn_entity(@valid.durable_container_key(), nil, %{}, opts)

    assert {:ok, child_id} =
             spawn_entity(@valid.durable_key(), parent_id, %{health: %{hp: 10}}, opts)

    assert [[^parent_id]] =
             rows("SELECT parent_id::text FROM entities WHERE id = $1::text::uuid", child_id)

    assert {:ok, [^child_id]} = EntitySupervisor.children(parent_id)
  end

  test "a transient child can attach under a transient container", %{opts: opts} do
    parent_id = AlchemyCore.Entity.Id.generate()

    assert {:ok, _pid} =
             EntitySupervisor.attach(
               parent_id,
               AlchemyCore.FixtureEntities.SpawnEntity,
               %{id: parent_id, parent: nil, components: Components.new()},
               container: true
             )

    on_exit(fn -> EntitySupervisor.detach(parent_id) end)
    entities = count("entities")

    assert {:ok, child_id} = spawn_entity(@valid.transient_key(), parent_id, %{}, opts)
    assert {:ok, [^child_id]} = EntitySupervisor.children(parent_id)
    assert count("entities") == entities
  end
end
