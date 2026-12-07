defmodule AlchemyCore.Notifier.Poller do
  @moduledoc false
  use GenServer
  require Logger

  alias AlchemyCore.Notifier.Store

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: opts[:name])
  def pause(server), do: GenServer.call(server, :pause, :infinity)
  def resume(server), do: GenServer.call(server, :resume)
  def wake(server), do: GenServer.cast(server, :wake)
  def sync(server), do: GenServer.call(server, :sync)

  @impl true
  def init(opts) do
    send(self(), :tick)

    {:ok,
     %{
       opts: opts,
       paused: false,
       unavailable: false,
       busy: MapSet.new(),
       monitors: %{},
       pause_waiters: []
     }}
  end

  @impl true
  def handle_call(:sync, _from, state), do: {:reply, :ok, state}

  def handle_call(:pause, from, state) do
    paused = %{state | paused: true}

    if MapSet.size(paused.busy) == 0 do
      {:reply, :ok, paused}
    else
      {:noreply, %{paused | pause_waiters: [from | paused.pause_waiters]}}
    end
  end

  def handle_call(:resume, _from, state) do
    send(self(), :drain)
    {:reply, :ok, %{state | paused: false}}
  end

  @impl true
  def handle_cast({:idle, worker, claimed?}, state) do
    if claimed?, do: send(self(), :drain)
    {:noreply, finish_pause(%{state | busy: MapSet.delete(state.busy, worker)})}
  end

  def handle_cast({:outage, error}, state), do: {:noreply, outage(state, error)}

  def handle_cast(:wake, state) do
    send(self(), :drain)
    {:noreply, state}
  end

  @impl true
  def handle_info(:tick, state) do
    state = drain(state, true)
    Process.send_after(self(), :tick, state.opts[:poll_interval_ms])
    {:noreply, state}
  end

  def handle_info(:drain, state), do: {:noreply, drain(state, false)}

  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    if Map.get(state.monitors, pid) == ref do
      next = %{
        state
        | busy: MapSet.delete(state.busy, pid),
          monitors: Map.delete(state.monitors, pid)
      }

      unless next.paused, do: send(self(), :drain)
      {:noreply, finish_pause(next)}
    else
      {:noreply, state}
    end
  end

  defp drain(%{paused: true} = state, _reconcile), do: state

  defp drain(state, reconcile) do
    try do
      if reconcile do
        repo = state.opts[:repo] || Alchemy.Repo
        ttl = state.opts[:outbound_ttl_ms]
        Enum.each(Store.expire(repo, ttl), &emit(:expired, &1))

        Enum.each(
          Store.reconcile(repo, state.opts[:max_attempts], state.opts[:retry_base_ms], ttl),
          fn row ->
            emit(:failed, row)
            if row.state == "dead_letter", do: emit(:dead_lettered, row)
          end
        )
      end

      Enum.reduce(state.opts[:workers], %{state | unavailable: false}, fn worker, acc ->
        case GenServer.whereis(worker) do
          nil ->
            acc

          pid ->
            if MapSet.member?(acc.busy, pid) do
              acc
            else
              acc = monitor_worker(acc, pid)
              send(pid, :work)
              %{acc | busy: MapSet.put(acc.busy, pid)}
            end
        end
      end)
    rescue
      error -> outage(state, error)
    catch
      kind, reason -> outage(state, {kind, reason})
    end
  end

  defp outage(state, error) do
    unless state.unavailable,
      do: Logger.warning("notifier database unavailable: #{inspect(error)}")

    %{state | unavailable: true}
  end

  defp monitor_worker(state, pid) do
    if Map.has_key?(state.monitors, pid) do
      state
    else
      %{state | monitors: Map.put(state.monitors, pid, Process.monitor(pid))}
    end
  end

  defp finish_pause(%{busy: busy} = state) do
    if MapSet.size(busy) == 0 do
      Enum.each(state.pause_waiters, &GenServer.reply(&1, :ok))
      %{state | pause_waiters: []}
    else
      state
    end
  end

  def emit(event, row) do
    :telemetry.execute(
      [:alchemy, :notifier, :message, event],
      %{count: 1},
      Map.take(row, [:id, :route_key, :sequence])
    )
  end
end
