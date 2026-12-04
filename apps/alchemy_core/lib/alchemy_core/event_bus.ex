defmodule AlchemyCore.EventBus do
  @moduledoc "Event dispatch placeholder (#30)."

  use GenServer, restart: :permanent

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    {:ok, %{}}
  end
end
