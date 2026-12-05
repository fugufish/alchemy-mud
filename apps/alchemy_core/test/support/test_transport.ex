defmodule AlchemyCore.TestTransport do
  @moduledoc false
  @behaviour AlchemyCore.Transport
  use GenServer
  import Kernel, except: [send: 2]

  alias AlchemyCore.Transport.Handle

  def connect(opts) do
    {:ok, client} = GenServer.start_link(__MODULE__, self())
    handle = %Handle{adapter: __MODULE__, ref: make_ref(), pid: client, peer: :test_peer}
    :ok = GenServer.call(client, {:set_ref, handle.ref})

    case apply(AlchemyCore.Connection, :start, [handle, opts]) do
      {:ok, conn} ->
        GenServer.call(client, {:set_connection, conn, handle.ref})
        client

      other ->
        GenServer.stop(client)
        raise "connection start failed: #{inspect(other)}"
    end
  end

  def conn_pid(client), do: GenServer.call(client, :conn)

  def write(client, bytes),
    do: GenServer.call(client, {:write, IO.iodata_to_binary(bytes)}, 5_000)

  def recv(client, timeout \\ 1_000), do: GenServer.call(client, :recv, timeout)
  def stall(client), do: GenServer.call(client, :stall)

  def await_closed(client, timeout \\ 1_000) do
    try do
      GenServer.call(client, :await_closed, timeout)
    catch
      :exit, {:timeout, _} -> {:error, :timeout}
      :exit, {:noproc, _} -> {:error, :client_down}
    end
  end

  @impl AlchemyCore.Transport
  def child_spec(_opts), do: %{id: __MODULE__, start: {Agent, :start_link, [fn -> nil end]}}

  @impl AlchemyCore.Transport
  def listener_port(_pid), do: {:error, :in_memory}

  @impl AlchemyCore.Transport
  def send(%Handle{pid: pid, ref: ref}, bytes) do
    GenServer.cast(pid, {:output, ref, IO.iodata_to_binary(bytes)})
    :ok
  end

  @impl AlchemyCore.Transport
  def ack(%Handle{pid: pid, ref: ref}) do
    GenServer.cast(pid, {:ack, ref})
    :ok
  end

  @impl AlchemyCore.Transport
  def close(%Handle{pid: pid}) do
    GenServer.cast(pid, :server_close)
    :ok
  end

  def close(client) when is_pid(client), do: GenServer.call(client, :close)

  @impl true
  def init(owner),
    do:
      {:ok,
       %{
         owner: owner,
         conn: nil,
         ref: nil,
         output: :queue.new(),
         pending_sent: [],
         recv: nil,
         write: nil,
         closed: false,
         transport_closed: false,
         stall: false,
         closed_waiter: nil
       }}

  @impl true
  def handle_call({:set_ref, ref}, _from, state), do: {:reply, :ok, %{state | ref: ref}}

  def handle_call({:set_connection, conn, ref}, _from, state) do
    Process.monitor(conn)

    unless state.stall do
      Enum.each(state.pending_sent, fn pending_ref ->
        Kernel.send(conn, {:alchemy_transport, pending_ref, :sent})
      end)
    end

    {:reply, :ok, %{state | conn: conn, ref: ref, pending_sent: []}}
  end

  def handle_call(:conn, _from, state), do: {:reply, state.conn, state}
  def handle_call(:stall, _from, state), do: {:reply, :ok, %{state | stall: true}}

  def handle_call({:write, _bytes}, _from, %{closed: true} = state),
    do: {:reply, {:error, :closed}, state}

  def handle_call({:write, bytes}, from, state) do
    Kernel.send(state.conn, {:alchemy_transport, state.ref, {:data, bytes}})
    {:noreply, %{state | write: from}}
  end

  def handle_call(:recv, from, state) do
    case :queue.out(state.output) do
      {{:value, bytes}, output} -> {:reply, {:ok, bytes}, %{state | output: output}}
      {:empty, _} when state.closed -> {:reply, {:error, :closed}, state}
      {:empty, _} -> {:noreply, %{state | recv: from}}
    end
  end

  def handle_call(:close, _from, state) do
    Kernel.send(state.conn, {:alchemy_transport, state.ref, :closed})
    {:reply, :ok, %{state | closed: true}}
  end

  def handle_call(:await_closed, _from, %{transport_closed: true} = state),
    do: {:reply, :ok, state}

  def handle_call(:await_closed, from, state), do: {:noreply, %{state | closed_waiter: from}}

  @impl true
  def handle_cast({:ack, ref}, %{ref: ref, write: from} = state) when not is_nil(from) do
    GenServer.reply(from, :ok)
    {:noreply, %{state | write: nil}}
  end

  def handle_cast({:output, ref, bytes}, %{ref: ref} = state) do
    state =
      cond do
        state.stall ->
          state

        is_pid(state.conn) ->
          Kernel.send(state.conn, {:alchemy_transport, ref, :sent})
          state

        true ->
          %{state | pending_sent: [ref | state.pending_sent]}
      end

    case state.recv do
      nil ->
        {:noreply, %{state | output: :queue.in(bytes, state.output)}}

      from ->
        GenServer.reply(from, {:ok, bytes})
        {:noreply, %{state | recv: nil}}
    end
  end

  def handle_cast(:server_close, state),
    do: {:noreply, closed(%{state | transport_closed: true})}

  @impl true
  def handle_info({:DOWN, _, :process, conn, _}, %{conn: conn} = state),
    do: {:noreply, closed(state)}

  defp closed(state) do
    if state.closed_waiter and state.transport_closed,
      do: GenServer.reply(state.closed_waiter, :ok)

    if state.recv, do: GenServer.reply(state.recv, {:error, :closed})
    if state.write, do: GenServer.reply(state.write, {:error, :closed})

    %{
      state
      | closed: true,
        closed_waiter: if(state.transport_closed, do: nil, else: state.closed_waiter),
        recv: nil,
        write: nil
    }
  end
end
