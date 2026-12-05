defmodule AlchemyFixturePlugin.Manifest do
  @moduledoc """
  Test fixture plugin used to exercise plugin migrations.

  This application is not part of the `alchemy` release.
  """

  @behaviour Alchemy.Plugin

  @impl true
  def manifest do
    %Alchemy.Plugin.Manifest{
      id: :fixture_plugin,
      version: "1.0.0",
      contract_version: Alchemy.Plugin.contract_version()
    }
  end
end
