defmodule AlchemyCore.Transport.ThousandIsland do
  @moduledoc "TCP transport backed by Thousand Island."
  @behaviour AlchemyCore.Transport

  alias AlchemyCore.Transport.Handle

  @impl true
  def child_spec(opts) do
    port = Keyword.fetch!(opts, :port)
    connection = Keyword.fetch!(opts, :connection)
    transport_options = Keyword.get(opts, :transport_options, [])

    spec =
      ThousandIsland.child_spec(
        port: port,
        handler_module: __MODULE__.Handler,
        handler_options: %{connection: connection},
        read_timeout: :infinity,
        transport_options: transport_options
      )

    %{spec | id: __MODULE__}
  end

  @impl true
  def listener_port(pid) do
    case ThousandIsland.listener_info(pid) do
      {:ok, {_ip, port}} -> {:ok, port}
      other -> other
    end
  end

  @impl true
  def send(%Handle{pid: pid, ref: ref}, bytes) do
    Kernel.send(pid, {:alchemy_write, ref, bytes})
    :ok
  end

  @impl true
  def ack(%Handle{pid: pid, ref: ref}) do
    Kernel.send(pid, {:alchemy_ack, ref})
    :ok
  end

  @impl true
  def close(%Handle{ref: ref}) do
    case Registry.lookup(AlchemyCore.Registry, {__MODULE__, ref}) do
      [{_pid, socket}] -> _ = ThousandIsland.Socket.shutdown(socket, :read_write)
      [] -> :ok
    end

    :ok
  end
end
