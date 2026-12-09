defmodule AlchemyCore.EntityUnknownTypeTest do
  # S11: unknown types are skipped; a known-type Store.Error does not abort siblings.
  use ExUnit.Case, async: false

  alias AlchemyCore.Entity.Store.Error, as: StoreError
  alias AlchemyCore.EntityHelpers, as: H
  alias AlchemyCore.EntitySupervisor
  alias AlchemyCore.TestFixtures.EntityLifecycle, as: Types

  setup do
    context = H.setup_lifecycle!()
    H.attach_lifecycle_telemetry()
    context
  end

  test "S11 an unknown entity type is skipped before load and leaves the row unchanged", %{
    opts: opts
  } do
    assert {:ok, world_id} = H.spawn_registered(Types.container_key(), nil, %{}, opts)
    bogus = H.stored_entity!(:probe_item, world_id)
    H.detach_later(bogus.id)

    Alchemy.Repo.query!(
      "UPDATE entities SET type = $2 WHERE id = $1::text::uuid",
      [bogus.id, "no_such_type"]
    )

    # Unknown component key: Store.load/3 fails if the type check does not run first.
    H.insert_component!(bogus.id, "unreadable", 1, ~s({"nope":true}))
    sibling = H.stored_entity!(:probe_item, world_id)
    H.detach_later(sibling.id)
    bogus_id = bogus.id

    assert :ok = H.await_loader_pass(world_id, opts, [sibling.id])

    {measurements, meta} = H.await_telemetry([:alchemy, :entity, :unknown_type])
    assert measurements == %{count: 1}

    assert meta == %{
             entity_id: bogus_id,
             owner_plugin: "entity_lifecycle",
             type: "no_such_type",
             parent_id: world_id
           }

    refute_receive {:entity_telemetry, [:alchemy, :entity, :load_failed], _,
                    %{entity_id: ^bogus_id}},
                   0

    assert entity_row!(bogus_id) == {"no_such_type", nil}
    assert H.component_json(bogus_id, "unreadable") == %{"nope" => true}
    assert EntitySupervisor.whereis(bogus.id) == nil
    assert EntitySupervisor.status(sibling.id) == :running
  end

  test "S11 a known-type Store.Error does not abort sibling loads", %{opts: opts} do
    assert {:ok, world_id} = H.spawn_registered(Types.container_key(), nil, %{}, opts)
    broken = H.stored_entity!(:probe_item, world_id)
    sibling = H.stored_entity!(:probe_item, world_id)
    H.detach_later(broken.id)
    H.detach_later(sibling.id)
    broken_id = broken.id
    sibling_id = sibling.id
    H.insert_component!(broken_id, "unreadable", 1, ~s({"nope":true}))

    assert :ok = H.await_loader_pass(world_id, opts, [sibling.id])

    {measurements, meta} = H.await_telemetry([:alchemy, :entity, :load_failed])
    assert measurements == %{count: 1}
    assert meta.entity_id == broken_id
    assert meta.parent_id == world_id
    assert Enum.sort(Map.keys(meta)) == [:entity_id, :parent_id, :reason]

    error = store_error!(meta.reason)
    assert error.entity_id == broken_id
    assert error.key == "unreadable"
    assert error.reason == :unknown_component

    refute_receive {:entity_telemetry, [:alchemy, :entity, :unknown_type], _,
                    %{entity_id: ^broken_id}},
                   0

    assert EntitySupervisor.whereis(broken.id) == nil
    assert EntitySupervisor.status(sibling.id) == :running
    assert {:ok, [^sibling_id]} = EntitySupervisor.children(world_id)
  end

  defp entity_row!(id) do
    %{rows: [[type, quarantined_at]]} =
      Alchemy.Repo.query!(
        "SELECT type, quarantined_at FROM entities WHERE id = $1::text::uuid",
        [id]
      )

    {type, quarantined_at}
  end

  defp store_error!(%StoreError{} = error), do: error
  defp store_error!({:error, %StoreError{} = error}), do: error

  defp store_error!(other) do
    flunk("expected a Store.Error load failure, got #{inspect(other)}")
  end
end
