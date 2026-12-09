defmodule AlchemyCalendar.Manifest do
  @moduledoc """
  Calendar definitions, conversion and durable world clocks.

  The plugin declares one child, `AlchemyCalendar.WorldClock.Supervisor`,
  which owns the per-world clock workers. Workers start lazily when a
  world's clock is first used; nothing runs at boot beyond that empty
  supervisor. Core loads the plugin, and starts that child, only when
  `:alchemy_calendar` is in `:alchemy_runtime, :plugins`. Run the plugin's
  migrations before starting it.
  """

  @behaviour Alchemy.Plugin

  @doc "Returns the calendar plugin manifest."
  @impl true
  def manifest do
    %Alchemy.Plugin.Manifest{
      id: :calendar,
      version: "0.1.0",
      contract_version: Alchemy.Plugin.contract_version(),
      children: [AlchemyCalendar.WorldClock.Supervisor]
    }
  end
end
