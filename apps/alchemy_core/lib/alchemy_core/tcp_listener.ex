defmodule AlchemyCore.TcpListener do
  @moduledoc "TCP listener placeholder; socket accept is issue #3."

  use GenServer, restart: :permanent

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    case Process.whereis(AlchemyCore.PluginSupervisor) do
      pid when is_pid(pid) ->
        {:ok, %{}}

      _ ->
        raise "AlchemyCore.TcpListener requires AlchemyCore.PluginSupervisor to be registered"
    end
  end
end
