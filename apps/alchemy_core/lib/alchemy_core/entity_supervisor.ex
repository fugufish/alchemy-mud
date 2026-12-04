defmodule AlchemyCore.EntitySupervisor do
  @moduledoc "Entity supervisor placeholder (#32)."

  use Supervisor, restart: :permanent

  def start_link(opts) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    Supervisor.init([], strategy: :one_for_one)
  end
end
