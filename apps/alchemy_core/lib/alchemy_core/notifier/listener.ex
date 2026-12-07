defmodule AlchemyCore.Notifier.Listener do
  @moduledoc false
  use GenServer

  alias AlchemyCore.Notifier.Poller

  @connection_keys [
    :hostname,
    :port,
    :username,
    :password,
    :database,
    :socket_dir,
    :ssl,
    :ssl_opts,
    :parameters,
    :connect_timeout,
    :timeout
  ]

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: opts[:name])
  def pause(server), do: GenServer.call(server, :pause)
  def resume(server), do: GenServer.call(server, :resume)
  def await(server, timeout_ms), do: GenServer.call(server, :await, timeout_ms)

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    send(self(), :connect)

    {:ok,
     %{
       opts: opts,
       paused: false,
       connection: nil,
       monitor: nil,
       subscription: nil,
       waiters: [],
       backoff: 100
     }}
  end

  @impl true
  def handle_call(:pause, _from, state) do
    paused = %{state | paused: true, connection: nil, monitor: nil, subscription: nil}
    if state.monitor, do: Process.demonitor(state.monitor, [:flush])
    if state.connection, do: stop_connection(state.connection)
    Poller.sync(state.opts[:poller])
    {:reply, :ok, paused}
  end

  def handle_call(:resume, _from, state) do
    send(self(), :connect)
    {:reply, :ok, %{state | paused: false}}
  end

  def handle_call(:await, _from, %{subscription: subscription} = state)
      when not is_nil(subscription),
      do: {:reply, :ok, state}

  def handle_call(:await, from, state), do: {:noreply, %{state | waiters: [from | state.waiters]}}

  @impl true
  def handle_info(:connect, %{paused: true} = state), do: {:noreply, state}
  def handle_info(:connect, %{connection: pid} = state) when is_pid(pid), do: {:noreply, state}

  def handle_info(:connect, state) do
    repo = state.opts[:repo] || Alchemy.Repo
    config = Keyword.take(repo.config(), @connection_keys) |> Keyword.put(:auto_reconnect, false)

    case Postgrex.Notifications.start_link(config) do
      {:ok, pid} ->
        ref = Process.monitor(pid)

        case listen(pid) do
          {:ok, subscription} ->
            Enum.each(state.waiters, &GenServer.reply(&1, :ok))
            Poller.wake(state.opts[:poller])

            {:noreply,
             %{
               state
               | connection: pid,
                 monitor: ref,
                 subscription: subscription,
                 waiters: [],
                 backoff: 100
             }}

          {:error, error} ->
            Process.demonitor(ref, [:flush])
            stop_connection(pid)
            retry(state, error)
        end

      {:error, error} ->
        retry(state, error)
    end
  rescue
    error ->
      retry(state, error)
  catch
    kind, reason -> retry(state, {kind, reason})
  end

  def handle_info({:notification, pid, _ref, "alchemy_notifier", _id}, %{connection: pid} = state) do
    Poller.wake(state.opts[:poller])
    {:noreply, state}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{monitor: ref} = state) do
    retry(%{state | connection: nil, monitor: nil, subscription: nil}, :disconnected)
  end

  def handle_info({:EXIT, _pid, _reason}, state), do: {:noreply, state}
  def handle_info(_, state), do: {:noreply, state}

  defp listen(pid) do
    case Postgrex.Notifications.listen(pid, "alchemy_notifier") do
      {:ok, subscription} -> {:ok, subscription}
      other -> {:error, other}
    end
  rescue
    error -> {:error, error}
  catch
    kind, reason -> {:error, {kind, reason}}
  end

  defp stop_connection(pid) do
    GenServer.stop(pid, :normal, 1_000)
  catch
    :exit, _ -> :ok
  end

  defp retry(state, _error) do
    unless state.paused, do: Process.send_after(self(), :connect, state.backoff)
    {:noreply, %{state | backoff: min(state.backoff * 2, 30_000)}}
  end
end
