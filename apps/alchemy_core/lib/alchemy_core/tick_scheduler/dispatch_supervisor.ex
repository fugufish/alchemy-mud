defmodule AlchemyCore.TickScheduler.DispatchSupervisor do
  @moduledoc """
  The `Task.Supervisor` for scheduled-system work: one short-lived,
  temporary task per system dispatch or route cleanup, started by
  `AlchemyCore.TickScheduler` with `Task.Supervisor.async_nolink/2`, so a
  slow or crashing system never blocks or takes down the scheduler.
  """

  @doc false
  def child_spec(_opts) do
    Supervisor.child_spec({Task.Supervisor, name: __MODULE__}, id: __MODULE__)
  end
end
