defmodule AlchemyWorld.HierarchySpawnTest do
  use ExUnit.Case, async: false

  alias AlchemyWorld.TestHelpers, as: H
  alias AlchemyCore.EntitySupervisor

  setup do
    %{opts: H.setup!()}
  end

  test "S3 world to area to zone to room persists and attaches exact ancestry", %{opts: opts} do
    ids = H.chain(opts)

    for {type, parent} <- [world: nil, area: :world, zone: :area, room: :zone] do
      id = Map.fetch!(ids, type)
      parent_id = if parent, do: Map.fetch!(ids, parent), else: nil

      snapshot =
        H.stored(id, H.component_modules(opts[:registry], [:slug, :description, :region_meta]))

      assert snapshot.parent_id == parent_id
      assert snapshot.type == Atom.to_string(type)
      assert snapshot.owner_plugin == "world"
      assert is_pid(EntitySupervisor.whereis(id))
    end

    for {parent, child} <- [world: :area, area: :zone, zone: :room] do
      assert {:ok, [Map.fetch!(ids, child)]} == EntitySupervisor.children(Map.fetch!(ids, parent))
    end

    assert {:ok, []} == EntitySupervisor.children(ids.room)
  end

  test "S4 supplied slug and description match live and stored component state", %{opts: opts} do
    ids = H.chain(opts)
    modules = H.component_modules(opts[:registry], [:slug, :description, :region_meta])

    for type <- [:world, :area, :zone, :room] do
      id = Map.fetch!(ids, type)
      expected = H.payload(Atom.to_string(type))
      live = AlchemyCore.EntityHelpers.component_state(id)
      stored = H.stored(id, modules).components |> Alchemy.Entity.Components.state()
      assert Map.take(live, [:slug, :description]) == expected
      assert Map.take(stored, [:slug, :description]) == expected
    end

    for type <- [:area, :zone] do
      id = Map.fetch!(ids, type)
      expected = %{scope: nil, tags: %{}}
      assert AlchemyCore.EntityHelpers.component_state(id).region_meta == expected
      stored = H.stored(id, modules).components |> Alchemy.Entity.Components.state()
      assert stored.region_meta == expected
    end

    {:ok, short_description} =
      H.spawn(:room, ids.zone, %{slug: %{value: "short"}, description: %{name: "x"}}, opts)

    assert AlchemyCore.EntityHelpers.component_state(short_description).description ==
             %{name: "x", long_text: ""}

    stored = H.stored(short_description, modules).components |> Alchemy.Entity.Components.state()
    assert stored.description == %{name: "x", long_text: ""}
  end

  test "S5 omitted and invalid slug reject without writes or attach, valid slug survives reload",
       %{
         opts: opts
       } do
    {:ok, world} = H.spawn(:world, nil, H.payload("root"), opts)

    for {components, reason} <- [
          {%{description: %{name: "Missing"}}, :missing},
          {%{slug: %{value: ""}}, :blank},
          {%{slug: %{value: 42}}, :not_a_string},
          {%{slug: %{value: <<255>>}}, :not_storable}
        ] do
      assert_slug_error(
        H.rejected_call(world, fn -> H.spawn(:area, world, components, opts) end),
        reason
      )
    end

    {:ok, area} = H.spawn(:area, world, H.payload("stable-area"), opts)
    assert :ok == EntitySupervisor.detach(area)
    modules = H.component_modules(opts[:registry], [:slug, :description, :region_meta])
    stored = H.stored(area, modules).components |> Alchemy.Entity.Components.state()
    assert stored.slug == %{value: "stable-area"}
  end

  test "S5 direct core spawn also rejects a missing registered slug", %{opts: opts} do
    {:ok, world} = H.spawn(:world, nil, H.payload("root"), opts)

    assert {:error, {:component_cast, :slug, _reason}} =
             H.rejected_call(world, fn ->
               AlchemyCore.EntityHelpers.spawn_registered(
                 {:world, :area},
                 world,
                 %{description: %{name: "Missing slug"}},
                 opts
               )
             end)
  end

  test "S5 malformed component input returns a structured slug error without writes", %{
    opts: opts
  } do
    {:ok, world} = H.spawn(:world, nil, H.payload("root"), opts)

    for components <- [nil, "bare-slug", %{slug: "bare-slug"}] do
      assert_slug_error(
        H.rejected_call(world, fn -> H.spawn(:area, world, components, opts) end),
        :not_a_map
      )
    end
  end

  test "components not registered on the type are rejected without writes", %{opts: opts} do
    %{zone: zone} = H.chain(opts)
    region_meta = %{scope: "nowhere", tags: %{}}

    assert {:error, {:unknown_component, {:world, :world}, :region_meta}} =
             H.rejected_call(nil, fn ->
               H.spawn(
                 :world,
                 nil,
                 Map.put(H.payload("meta-world"), :region_meta, region_meta),
                 opts
               )
             end)

    assert {:error, {:unknown_component, {:world, :room}, :region_meta}} =
             H.rejected_call(zone, fn ->
               H.spawn(
                 :room,
                 zone,
                 Map.put(H.payload("meta-room"), :region_meta, region_meta),
                 opts
               )
             end)

    assert {:error, {:unknown_component, {:world, :world}, "slug"}} =
             H.rejected_call(nil, fn ->
               H.spawn(:world, nil, %{"slug" => %{value: "string-key"}}, opts)
             end)
  end

  test "an uppercase parent id is canonicalised before core spawn", %{opts: opts} do
    {:ok, world} = H.spawn(:world, nil, H.payload("root"), opts)
    {:ok, area} = H.spawn(:area, String.upcase(world), H.payload("upper-area"), opts)
    modules = H.component_modules(opts[:registry], [:slug, :description, :region_meta])
    assert H.stored(area, modules).parent_id == world
  end

  defp assert_slug_error({:error, {:component_cast, :slug, {:invalid_slug, reason}}}, reason),
    do: :ok

  defp assert_slug_error(other, reason) do
    flunk("expected a #{inspect(reason)} slug error, got: #{inspect(other)}")
  end
end
