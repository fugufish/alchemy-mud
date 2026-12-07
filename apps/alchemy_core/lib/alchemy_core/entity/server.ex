defmodule AlchemyCore.Entity.Server do
  @moduledoc """
  The process that runs an entity's `Alchemy.Entity` callbacks. Started last
  in the entity subtree by `AlchemyCore.Entity.Branch`, it registers the
  entity's address `{AlchemyCore.Entity, id}` only when the Branch publishes
  it as ready.

  In a container, a server exit restarts only the server, from the spec
  stored at the first start; `init/1` runs again with the original
  `attach_data`, and the new server is published as ready the same way.
  The container's helpers, Contents and children keep their pids.

  `children/1` takes a container's ready server pid and returns
  `AlchemyCore.EntitySupervisor.children/1` for that container. It does not
  call the server, so an entity may call it on `self()` from its callbacks.
  """

  use GenServer

  alias AlchemyCore.EventBus.{Route, Subscription}

  @registry AlchemyCore.Registry

  @doc false
  def start_link({entity_id, module, attach_data}) do
    GenServer.start_link(__MODULE__, {entity_id, module, attach_data})
  end

  @doc """
  The live child IDs of the container whose ready server is `server`. Same
  result as `AlchemyCore.EntitySupervisor.children/1`; `{:error, :not_found}`
  when `server` is not a ready entity server.
  """
  @spec children(pid()) ::
          {:ok, [term()]} | {:error, :not_found | :not_container | :unavailable}
  def children(server) do
    case for({AlchemyCore.Entity, id} <- Registry.keys(@registry, server), do: id) do
      [id | _] -> AlchemyCore.EntitySupervisor.children(id)
      [] -> {:error, :not_found}
    end
  end

  @impl true
  def init({entity_id, module, attach_data}) do
    Process.flag(:trap_exit, true)

    case module.init(attach_data) do
      {:ok, entity_state} ->
        {:ok,
         %{
           id: entity_id,
           module: module,
           entity_state: entity_state,
           seq: 0
         }}

      {:stop, reason} ->
        {:stop, reason}

      other ->
        {:stop, {:bad_return, other}}
    end
  end

  @impl true
  def handle_call({:publish_ready, incarnation}, _from, state) do
    {:ok, _owner} = Registry.register(@registry, {AlchemyCore.Entity, state.id}, incarnation)
    {:reply, :ok, state}
  end

  def handle_call({:dispatch, event}, _from, state) do
    {reply, state} = handle_event(event, state)
    {:reply, reply, state}
  end

  @impl true
  def handle_cast({:emit, event}, state) do
    {_reply, state} = handle_event(event, state)
    {:noreply, state}
  end

  @impl true
  def terminate(reason, state), do: state.module.terminate(reason, state.entity_state)

  defp handle_event(event, state) do
    seq = state.seq + 1
    event = %{event | seq: seq}

    Process.put(Subscription.context_key(), event)

    {:ok, reply, entity_state} =
      try do
        state.module.handle_event(event, state.entity_state)
      after
        Process.delete(Subscription.context_key())
      end

    result = Route.run_chain(event, [{{:entity, state.id}, reply}])
    {result, %{state | seq: seq, entity_state: entity_state}}
  end
end
