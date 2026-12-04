defmodule AlchemyCore.PluginSupervisor do
  @moduledoc "Plugin worker supervisor; plugin loading is issue #2."

  use Supervisor, restart: :permanent

  def start_link(opts) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    case Application.get_env(:alchemy_runtime, :plugins, []) do
      [] ->
        Supervisor.init([], strategy: :one_for_one)

      _plugins ->
        raise "plugin loading is issue #2"
    end
  end
end
