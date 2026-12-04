defmodule AlchemyRuntime do
  @moduledoc """
  Composition app for the Alchemy release.

  Runtime owns no game rules. It reads an explicit plugin list from config;
  `AlchemyCore.PluginSupervisor` loads those plugins at startup.
  """

  @doc """
  Returns the configured plugin list of OTP application atoms. A missing key
  means no plugins.
  """
  @spec plugins() :: [atom()]
  def plugins, do: Application.get_env(:alchemy_runtime, :plugins, [])
end
