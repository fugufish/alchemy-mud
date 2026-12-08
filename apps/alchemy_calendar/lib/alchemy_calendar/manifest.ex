defmodule AlchemyCalendar.Manifest do
  @moduledoc """
  Calendar definitions and conversion.

  This plugin starts no processes. Core loads it only when
  `:alchemy_calendar` is in `:alchemy_runtime, :plugins`.
  """

  @behaviour Alchemy.Plugin

  @doc "Returns the calendar plugin manifest."
  @impl true
  def manifest do
    %Alchemy.Plugin.Manifest{
      id: :calendar,
      version: "0.1.0",
      contract_version: Alchemy.Plugin.contract_version()
    }
  end
end
