defmodule AlchemyCore.Registries do
  @moduledoc "Registry placeholder."

  use Supervisor, restart: :permanent

  def start_link(opts) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    children = [
      {Registry, keys: :unique, name: AlchemyCore.Registry}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end
