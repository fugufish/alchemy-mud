defmodule AlchemyNaws.Manifest do
  @moduledoc "NAWS protocol plugin."

  @behaviour Alchemy.Plugin

  @impl true
  def manifest do
    %Alchemy.Plugin.Manifest{
      id: :naws,
      version: "0.1.0",
      contract_version: Alchemy.Plugin.contract_version(),
      requires: [],
      registrations: [
        %Alchemy.Plugin.Registration{
          type: :protocol_handlers,
          key: :naws,
          owner: :naws,
          module: AlchemyNaws.Handler,
          contract_version: Alchemy.Plugin.contract_version(),
          metadata: []
        }
      ]
    }
  end
end
