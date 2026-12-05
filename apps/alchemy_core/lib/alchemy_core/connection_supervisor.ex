defmodule AlchemyCore.ConnectionSupervisor do
  @moduledoc """
  Dynamic supervisor for `AlchemyCore.Connection` processes.

  Connections are `:temporary` children: a socket cannot be restarted, so a
  crashed connection is never replaced.
  """

  use DynamicSupervisor, restart: :permanent

  def start_link(opts) do
    DynamicSupervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    DynamicSupervisor.init(strategy: :one_for_one)
  end
end
