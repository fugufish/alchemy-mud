defmodule AlchemyCore.EntityStoreTest do
  # S6–S10: snapshot save and load. Store and Components are resolved at runtime.
  use ExUnit.Case, async: true

  alias AlchemyCore.ComponentFixtures.{Aura, Broken, Focus, Health, Poison, Versioned}

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Alchemy.Repo)
    :ok
  end

  test "S6 save keeps durable data, drops transient data, and bumps lock_version" do
    store = store!()
    components = components!()
    repo = Alchemy.Repo

    assert {:ok, snapshot} = store.insert(repo, %{type: "fixture"})
    before = snapshot.lock_version

    assert {:ok, state} = components.put(components.new(), Health, %{hp: 10})
    assert {:ok, state} = components.put(state, Aura, %{name: "bright"})

    assert {:ok, _saved} = store.save(repo, %{snapshot | components: state})

    assert {:ok, loaded} = store.load(repo, snapshot.id, [Health, Aura])
    assert loaded.lock_version > before
    assert components.state(loaded.components) == %{health: %{hp: 10}}
    refute Map.has_key?(components.state(loaded.components), :aura)

    assert {:error, :not_found} = store.load(repo, "not-a-uuid", [Health, Aura])
  end

  test "S7 load walks each upgrade step and save writes schema_version 3" do
    store = store!()
    components = components!()
    repo = Alchemy.Repo

    assert {:ok, snapshot} = store.insert(repo, %{type: "fixture"})

    insert_component!(repo, snapshot.id, "versioned", 1, ~s({"step":1}))
    Process.delete(:alchemy_component_fixture_versioned)

    assert {:ok, loaded} = store.load(repo, snapshot.id, [Versioned])
    assert Process.get(:alchemy_component_fixture_versioned) == [1, 2]
    assert components.state(loaded.components) == %{versioned: %{step: 3}}
    assert components.dirty(loaded.components) == MapSet.new([:versioned])

    assert {:ok, saved} = store.save(repo, loaded)

    %{rows: [[schema_version, data_text]]} =
      repo.query!(
        """
        SELECT schema_version, data::text
        FROM entity_components
        WHERE entity_id = $1::text::uuid AND key = $2
        """,
        [saved.id, "versioned"]
      )

    assert schema_version == 3
    assert JSON.decode!(data_text) == %{"step" => 3}
  end

  test "S8 a failed upgrade names the entity and key and returns no snapshot" do
    store = store!()
    repo = Alchemy.Repo

    assert {:ok, snapshot} = store.insert(repo, %{type: "fixture"})
    insert_component!(repo, snapshot.id, "broken", 1, ~s({"ok":true}))
    insert_component!(repo, snapshot.id, "focus", 1, ~s({"points":2}))

    error_mod = Module.concat(["AlchemyCore", "Entity", "Store", "Error"])
    result = store.load(repo, snapshot.id, [Broken, Focus])

    assert {:error, %{__struct__: ^error_mod} = error} = result
    assert error.entity_id == snapshot.id
    assert error.key == :broken
    message = Exception.message(error)
    assert message =~ snapshot.id
    assert message =~ "broken"
  end

  test "S9 deleting a durable component removes its row on the next save" do
    store = store!()
    components = components!()
    repo = Alchemy.Repo

    assert {:ok, snapshot} = store.insert(repo, %{type: "fixture"})
    assert {:ok, state} = components.put(components.new(), Health, %{hp: 4})
    assert {:ok, saved} = store.save(repo, %{snapshot | components: state})
    assert component_data(repo, saved.id, "health") == %{"hp" => 4}

    assert {:ok, state} = components.delete(saved.components, Health)
    assert {:ok, saved_again} = store.save(repo, %{saved | components: state})
    assert component_data(repo, saved_again.id, "health") == nil

    assert {:ok, loaded} = store.load(repo, saved_again.id, [Health])
    refute Map.has_key?(components.state(loaded.components), :health)
    assert loaded.lock_version > saved.lock_version
  end

  test "S10 an unencodable component rolls the save back" do
    store = store!()
    components = components!()
    repo = Alchemy.Repo

    assert {:ok, snapshot} = store.insert(repo, %{type: "fixture"})
    assert {:ok, state} = components.put(components.new(), Focus, %{points: 1})
    assert {:ok, saved} = store.save(repo, %{snapshot | components: state})

    recorded_version = lock_version!(repo, saved.id)
    assert component_data(repo, saved.id, "focus") == %{"points" => 1}

    assert {:ok, state} = components.put(saved.components, Focus, %{points: 99})
    assert {:ok, state} = components.put(state, Poison, %{})

    assert {:error, {:encode, :poison, _}} = store.save(repo, %{saved | components: state})

    assert lock_version!(repo, saved.id) == recorded_version
    assert component_data(repo, saved.id, "focus") == %{"points" => 1}
    assert component_data(repo, saved.id, "poison") == nil
  end

  defp store! do
    assert_loaded!(Module.concat(["AlchemyCore", "Entity", "Store"]))
  end

  defp components! do
    assert_loaded!(Module.concat(["Alchemy", "Entity", "Components"]))
  end

  defp assert_loaded!(module) do
    assert Code.ensure_loaded?(module),
           "expected #{inspect(module)} to be compiled and loadable"

    module
  end

  defp insert_component!(repo, entity_id, key, schema_version, json) do
    updated_at = DateTime.utc_now() |> DateTime.to_iso8601()

    repo.query!(
      """
      INSERT INTO entity_components
        (entity_id, key, schema_version, data, updated_at)
      VALUES ($1::text::uuid, $2, $3, $4::text::jsonb, $5::text::timestamptz)
      """,
      [entity_id, key, schema_version, json, updated_at]
    )
  end

  defp component_data(repo, entity_id, key) do
    %{rows: rows} =
      repo.query!(
        """
        SELECT data::text
        FROM entity_components
        WHERE entity_id = $1::text::uuid AND key = $2
        """,
        [entity_id, key]
      )

    case rows do
      [] -> nil
      [[data_text]] -> JSON.decode!(data_text)
    end
  end

  defp lock_version!(repo, entity_id) do
    %{rows: rows} =
      repo.query!(
        "SELECT lock_version FROM entities WHERE id = $1::text::uuid",
        [entity_id]
      )

    assert [[version]] = rows
    version
  end
end
