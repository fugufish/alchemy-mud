defmodule AlchemyCore.Transport.ThousandIsland.Handler do
  @moduledoc false
  use ThousandIsland.Handler

  alias AlchemyCore.Connection
  alias AlchemyCore.Transport.Handle
  alias AlchemyCore.Transport.ThousandIsland, as: Adapter

  @impl ThousandIsland.Handler
  def handle_connection(socket, %{connection: opts} = state) do
    case ThousandIsland.Socket.peername(socket) do
      {:ok, peer} -> start_connection(socket, opts, state, peer)
      {:error, _reason} -> {:close, state}
    end
  end

  defp start_connection(socket, opts, state, peer) do
    ref = make_ref()
    {:ok, _} = Registry.register(AlchemyCore.Registry, {Adapter, ref}, socket)
    handle = %Handle{adapter: Adapter, ref: ref, pid: self(), peer: peer}

    case Connection.start(handle, opts) do
      {:ok, conn} ->
        monitor = Process.monitor(conn)
        {:continue, Map.merge(state, %{conn: conn, ref: ref, monitor: monitor})}

      {:error, reason} ->
        {:error, reason, state}
    end
  end

  @impl ThousandIsland.Handler
  def handle_data(data, _socket, %{conn: conn, ref: ref, monitor: monitor} = state) do
    send(conn, {:alchemy_transport, ref, {:data, data}})

    receive do
      {:alchemy_ack, ^ref} -> {:continue, state}
      {:DOWN, ^monitor, :process, ^conn, _reason} -> {:close, state}
    end
  end

  @impl ThousandIsland.Handler
  def handle_close(_socket, state), do: notify_closed(state)

  @impl ThousandIsland.Handler
  def handle_error(_reason, _socket, state), do: notify_closed(state)

  @impl ThousandIsland.Handler
  def handle_shutdown(_socket, state), do: notify_closed(state)

  @impl GenServer
  def handle_info({:alchemy_write, ref, bytes}, {socket, %{conn: conn, ref: ref} = state}) do
    result =
      case ThousandIsland.Socket.send(socket, bytes) do
        :ok -> :sent
        {:error, reason} -> {:error, reason}
      end

    send(conn, {:alchemy_transport, ref, result})
    {:noreply, {socket, state}, socket.read_timeout}
  end

  def handle_info(
        {:DOWN, monitor, :process, conn, _reason},
        {socket, %{conn: conn, monitor: monitor} = state}
      ) do
    _ = ThousandIsland.Socket.close(socket)
    {:stop, :normal, {socket, state}}
  end

  def handle_info(
        {:EXIT, raw_socket, _reason},
        {%ThousandIsland.Socket{socket: raw_socket} = socket, state}
      ) do
    {:stop, :normal, {socket, state}}
  end

  def handle_info(_message, {nil, state}), do: {:noreply, {nil, state}}

  def handle_info(_message, {%ThousandIsland.Socket{} = socket, state}) do
    {:noreply, {socket, state}, socket.read_timeout}
  end

  defp notify_closed(%{conn: conn, ref: ref}) do
    send(conn, {:alchemy_transport, ref, :closed})
    :ok
  end

  defp notify_closed(_state), do: :ok
end
