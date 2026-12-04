defmodule AlchemyRuntime do
  @moduledoc """
  Composition app for the Alchemy release.

  Runtime owns no game rules. It reads an explicit plugin list from config;
  loading plugins is issue #2.
  """

  @doc """
  Returns the configured plugin list. A missing key means no plugins.
  """
  @spec plugins() :: [module()]
  def plugins, do: Application.get_env(:alchemy_runtime, :plugins, [])
end
