defmodule AlchemyWeb.Manifest do
  @moduledoc "Web plugin shell. This application starts no listener."

  @behaviour Alchemy.Plugin

  @impl true
  def manifest do
    %Alchemy.Plugin.Manifest{
      id: :alchemy_web,
      version: "0.1.0",
      contract_version: Alchemy.Plugin.contract_version(),
      requires: [],
      registrations: [],
      children: [],
      migrations: nil
    }
  end
end
