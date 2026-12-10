defmodule AlchemyWorld.TestHelpers do
  @moduledoc false

  alias AlchemyCore.EntitySupervisor

  def setup! do
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(Alchemy.Repo, shared: true)

    ExUnit.Callbacks.on_exit(fn ->
      if Process.alive?(owner), do: Ecto.Adapters.SQL.Sandbox.stop_owner(owner)
    end)

    table = :"world_registry_#{System.unique_integer([:positive])}"
    :ets.new(table, [:named_table, :set, :public])

    manifest = Module.concat(["AlchemyWorld", "Manifest"])

    if Code.ensure_loaded?(manifest) do
      for registration <- apply(manifest, :manifest, []).registrations do
        true = :ets.insert(table, {{registration.type, registration.key}, registration})
      end
    end

    [registry: table, repo: Alchemy.Repo]
  end

  def spawn(type, parent, components, opts) do
    result = apply(Module.concat(["AlchemyWorld"]), :spawn, [type, parent, components, opts])

    with {:ok, id} <- result do
      AlchemyCore.EntityHelpers.detach_later(id)
    end

    result
  end

  def payload(slug) do
    %{slug: %{value: slug}, description: %{name: slug, long_text: "About #{slug}"}}
  end

  def chain(opts) do
    {:ok, world} = spawn(:world, nil, payload("world"), opts)
    {:ok, area} = spawn(:area, world, payload("area"), opts)
    {:ok, zone} = spawn(:zone, area, payload("zone"), opts)
    {:ok, room} = spawn(:room, zone, payload("room"), opts)
    %{world: world, area: area, zone: zone, room: room}
  end

  def count(table) when table in ["entities", "entity_components"] do
    %{rows: [[count]]} = Alchemy.Repo.query!("SELECT count(*) FROM #{table}")
    count
  end

  def snapshot(parent) do
    %{
      entities: count("entities"),
      components: count("entity_components"),
      branches: DynamicSupervisor.which_children(EntitySupervisor),
      branch_ids:
        Registry.select(AlchemyCore.Registry, [
          {{{AlchemyCore.Entity.Branch, :"$1"}, :_, :_}, [], [:"$1"]}
        ])
        |> Enum.sort(),
      children: if(parent, do: EntitySupervisor.children(parent), else: nil)
    }
  end

  def assert_unchanged(before, parent, queries) do
    import ExUnit.Assertions
    assert snapshot(parent) == before

    assert Enum.filter(
             queries,
             &Regex.match?(
               ~r/\b(?:INSERT\s+INTO|UPDATE|DELETE\s+FROM)\s+(?:"?public"?\.)?"?(?:entities|entity_components)"?\b/i,
               &1
             )
           ) ==
             []
  end

  def rejected_call(parent, fun) do
    before = snapshot(parent)
    test_pid = self()
    handler_id = {__MODULE__, make_ref()}

    :ok =
      :telemetry.attach(
        handler_id,
        [:alchemy, :repo, :query],
        &__MODULE__.forward_query/4,
        {test_pid, handler_id}
      )

    ExUnit.Callbacks.on_exit(fn -> :telemetry.detach(handler_id) end)

    result =
      try do
        fun.()
      after
        :telemetry.detach(handler_id)
      end

    assert_unchanged(before, parent, collect_queries(handler_id, []))
    result
  end

  def forward_query(_event, _measurements, %{query: query}, {test_pid, handler_id}) do
    if self() == test_pid, do: send(test_pid, {handler_id, query})
    :ok
  end

  def stored(id, modules) do
    {:ok, snapshot} = AlchemyCore.Entity.Store.load(Alchemy.Repo, id, modules)
    snapshot
  end

  def component_modules(registry, keys) do
    Enum.map(keys, fn key ->
      {:ok, registration} = AlchemyCore.PluginRegistry.fetch(:components, key, registry)
      registration.module
    end)
  end

  def assert_invalid_parent(type, parent, expected, actual, opts) do
    import ExUnit.Assertions
    # Known world parents use type atoms; foreign owners retain their stored strings.
    assert {:error, {:invalid_parent, ^expected, ^actual}} =
             rejected_call(parent_if_live(parent), fn ->
               spawn(type, parent, payload("rejected-#{type}"), opts)
             end)
  end

  defp collect_queries(handler_id, acc) do
    receive do
      {^handler_id, query} -> collect_queries(handler_id, [query | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp parent_if_live(parent) do
    if parent && EntitySupervisor.whereis(parent), do: parent, else: nil
  end
end
