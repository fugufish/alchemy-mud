defmodule AlchemyCore.Notifier.SessionRoutes do
  @moduledoc "Local monitored bindings for exact session incarnations."
  use GenServer

  def start_link(_opts), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)

  def bind(session_id, incarnation, pid),
    do: GenServer.call(__MODULE__, {:bind, {session_id, incarnation}, pid})

  def unbind(session_id, incarnation),
    do: GenServer.call(__MODULE__, {:unbind, {session_id, incarnation}})

  def lookup(session_id, incarnation),
    do: GenServer.call(__MODULE__, {:lookup, {session_id, incarnation}})

  @impl true
  def init(_), do: {:ok, %{bindings: %{}, monitors: %{}}}

  @impl true
  def handle_call({:bind, key, pid}, _from, state) when is_pid(pid) do
    state = remove(state, key)
    ref = Process.monitor(pid)

    {:reply, :ok,
     %{
       state
       | bindings: Map.put(state.bindings, key, pid),
         monitors: Map.put(state.monitors, key, ref)
     }}
  end

  def handle_call({:unbind, key}, _from, state), do: {:reply, :ok, remove(state, key)}

  def handle_call({:lookup, key}, _from, state) do
    pid = Map.get(state.bindings, key)
    {:reply, if(is_pid(pid) and Process.alive?(pid), do: {:ok, pid}, else: :error), state}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case Enum.find(state.monitors, fn {_key, value} -> value == ref end) do
      {key, _} -> {:noreply, remove(state, key)}
      nil -> {:noreply, state}
    end
  end

  defp remove(state, key) do
    if ref = Map.get(state.monitors, key), do: Process.demonitor(ref, [:flush])

    %{
      state
      | bindings: Map.delete(state.bindings, key),
        monitors: Map.delete(state.monitors, key)
    }
  end
end
