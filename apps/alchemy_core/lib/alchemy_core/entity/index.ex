defmodule AlchemyCore.Entity.Index do
  @moduledoc """
  A single-node, membership-only index of ready entities. The public ETS
  table contains forward rows `{{:component, key, id}}` and
  `{{:parent, parent_id, child_id}}`, with reverse `{:entity, id, relation}`
  rows for cleanup. It never stores component values.

  An entity gathers keys while pending and publishes them when ready. Spawned
  component keys are seeded before entity initialization. Later component
  writes update its membership directly. Membership follows writes; a callback
  that discards a written struct can leave the index out of sync. Each server
  has one membership set.

  Normal termination removes rows before the server exits; a monitor `DOWN`
  cleans up crashes. A query racing an unprocessed `DOWN` may still return
  that entity's id. Same-pid re-registration deletes and then re-inserts rows
  non-atomically, so a query may briefly miss the entity. The index is local
  to this node. A system never changes component data directly: it queries
  ids and emits events so each entity applies its own changes.
  """

  use GenServer

  @table :alchemy_entity_index
  @owners :alchemy_entity_index_owners
  @context {__MODULE__, :context}

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    state =
      :ets.foldl(
        fn {id, pid}, state ->
          ref = Process.monitor(pid)
          put_owner(state, id, pid, ref)
        end,
        %{owners: %{}, refs: %{}},
        @owners
      )

    for {id, pid} <-
          Registry.select(AlchemyCore.Registry, [
            {{{AlchemyCore.Entity, :"$1"}, :"$2", :_}, [], [{{:"$1", :"$2"}}]}
          ]),
        :ets.lookup(@owners, id) != [{id, pid}] do
      send(pid, {:alchemy_entity_index, :reregister})
    end

    {:ok, state}
  end

  @doc "Returns the membership table name for inspection."
  def membership_table, do: @table

  @doc "Returns the current indexed owner of an entity, if any."
  def owner(id) do
    table_call(@owners, nil, fn table ->
      case :ets.lookup(table, id) do
        [{^id, pid}] -> pid
        [] -> nil
      end
    end)
  end

  @doc "Returns ids with the given component key."
  def with_component(key) do
    table_call(@table, [], fn table ->
      :ets.select(table, [{{{:component, key, :"$1"}}, [], [:"$1"]}])
    end)
  end

  @doc "Returns ids containing every key. An empty key list is invalid."
  def with_components([]), do: raise(ArgumentError, "at least one component key is required")

  def with_components(keys) do
    table_call(@table, [], fn table ->
      [smallest | rest] =
        Enum.sort_by(keys, fn key ->
          :ets.select_count(table, [{{{:component, key, :_}}, [], [true]}])
        end)

      ids = :ets.select(table, [{{{:component, smallest, :"$1"}}, [], [:"$1"]}])

      Enum.filter(ids, fn id ->
        Enum.all?(rest, &:ets.member(table, {:component, &1, id}))
      end)
    end)
  end

  @doc "Returns ready child ids of a container."
  def children_of(parent_id) do
    table_call(@table, [], fn table ->
      :ets.select(table, [{{{:parent, parent_id, :"$1"}}, [], [:"$1"]}])
    end)
  end

  @doc "Returns the entity id for the current server process, or nil."
  def current_entity, do: context() && context().id

  @doc false
  def enter(id) do
    Process.put(@context, %{id: id, phase: :pending, keys: MapSet.new(), parent: nil})
    :ok
  end

  @doc false
  def tracked do
    case context() do
      nil -> {MapSet.new(), nil}
      %{keys: keys, parent: parent} -> {keys, parent}
    end
  end

  @doc false
  def track_put(key) do
    if ctx = context() do
      live_update(ctx, &insert_relation(&1, ctx.id, {:component, key}))
      Process.put(@context, %{ctx | keys: MapSet.put(ctx.keys, key)})
    end

    :ok
  end

  @doc false
  def track_delete(key) do
    if ctx = context() do
      live_update(ctx, &delete_relation(&1, ctx.id, {:component, key}))
      Process.put(@context, %{ctx | keys: MapSet.delete(ctx.keys, key)})
    end

    :ok
  end

  @doc false
  def track_all(keys) do
    if ctx = context() do
      keys = MapSet.new(keys)

      live_update(ctx, fn table ->
        Enum.each(
          MapSet.difference(ctx.keys, keys),
          &delete_relation(table, ctx.id, {:component, &1})
        )

        Enum.each(
          MapSet.difference(keys, ctx.keys),
          &insert_relation(table, ctx.id, {:component, &1})
        )
      end)

      Process.put(@context, %{ctx | keys: keys})
    end

    :ok
  end

  @doc false
  def track_parent(parent) do
    if ctx = context() do
      live_update(ctx, fn table ->
        if ctx.parent != parent do
          if ctx.parent != nil, do: delete_relation(table, ctx.id, {:parent, ctx.parent})
          if parent != nil, do: insert_relation(table, ctx.id, {:parent, parent})
        end
      end)

      Process.put(@context, %{ctx | parent: parent})
    end

    :ok
  end

  @doc false
  def mark_live do
    if ctx = context(), do: Process.put(@context, %{ctx | phase: :live})
    :ok
  end

  @doc false
  def unregister_self do
    if ctx = context() do
      Process.put(@context, %{ctx | phase: :closed})
      if owner(ctx.id) in [nil, self()], do: delete_membership(ctx.id)
    end

    :ok
  end

  @doc "Registers the calling server's ready membership and parent."
  def register(id, parent, keys),
    do: GenServer.call(__MODULE__, {:register, id, parent, keys}, 2_000)

  @impl true
  def handle_call({:register, id, parent, keys}, {pid, _tag}, state) do
    state = drop_previous(state, id)
    ref = Process.monitor(pid)

    relations = Enum.map(keys, &{:component, &1})
    relations = if parent == nil, do: relations, else: [{:parent, parent} | relations]
    :ets.insert(@table, Enum.flat_map(relations, &relation_rows(id, &1)))
    :ets.insert(@owners, {id, pid})

    {:reply, :ok, put_owner(state, id, pid, ref)}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    case Map.pop(state.refs, ref) do
      {nil, _refs} ->
        {:noreply, state}

      {id, refs} ->
        if Map.get(state.owners, id) == {pid, ref} do
          if owner(id) == pid do
            delete_membership(id)
            :ets.delete(@owners, id)
          end

          {:noreply, %{state | owners: Map.delete(state.owners, id), refs: refs}}
        else
          {:noreply, %{state | refs: refs}}
        end
    end
  end

  defp context, do: Process.get(@context)

  defp live_update(%{phase: :live, id: id}, fun) do
    table_call(@owners, :ok, fn owners ->
      table_call(@table, :ok, fn membership ->
        if :ets.lookup(owners, id) == [{id, self()}], do: fun.(membership)
        :ok
      end)
    end)
  end

  defp live_update(_ctx, _fun), do: :ok

  defp put_owner(state, id, pid, ref) do
    %{state | owners: Map.put(state.owners, id, {pid, ref}), refs: Map.put(state.refs, ref, id)}
  end

  defp drop_previous(state, id) do
    state =
      case Map.pop(state.owners, id) do
        {nil, _owners} ->
          state

        {{_pid, ref}, owners} ->
          Process.demonitor(ref, [:flush])
          %{state | owners: owners, refs: Map.delete(state.refs, ref)}
      end

    delete_membership(id)
    :ets.delete(@owners, id)
    state
  end

  defp delete_membership(id) do
    table_call(@table, :ok, fn table ->
      for {{:entity, ^id, relation}} <- :ets.match_object(table, {{:entity, id, :_}}) do
        delete_relation(table, id, relation)
      end

      :ok
    end)
  end

  defp insert_relation(table, id, relation), do: :ets.insert(table, relation_rows(id, relation))

  defp relation_rows(id, relation), do: [{forward(id, relation)}, {{:entity, id, relation}}]

  defp delete_relation(table, id, relation) do
    :ets.delete(table, forward(id, relation))
    :ets.delete(table, {:entity, id, relation})
  end

  defp table_call(name, fallback, fun) do
    case :ets.whereis(name) do
      :undefined ->
        fallback

      table ->
        try do
          fun.(table)
        rescue
          error in ArgumentError ->
            if :ets.info(table) == :undefined, do: fallback, else: reraise(error, __STACKTRACE__)
        end
    end
  end

  defp forward(id, {:component, key}), do: {:component, key, id}
  defp forward(id, {:parent, parent}), do: {:parent, parent, id}
end
