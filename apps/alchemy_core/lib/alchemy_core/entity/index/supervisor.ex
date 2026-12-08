defmodule AlchemyCore.Entity.IndexSupervisor do
  @moduledoc false

  use Supervisor

  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    Supervisor.init(
      [AlchemyCore.Entity.Index.Tables, AlchemyCore.Entity.Index],
      strategy: :rest_for_one
    )
  end
end
