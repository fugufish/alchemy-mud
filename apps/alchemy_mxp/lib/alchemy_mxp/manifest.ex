defmodule AlchemyMxp.Manifest do
  @moduledoc "MXP protocol plugin manifest."

  @behaviour Alchemy.Plugin

  @impl true
  def manifest do
    %Alchemy.Plugin.Manifest{
      id: :mxp,
      version: "0.1.0",
      contract_version: Alchemy.Plugin.contract_version(),
      requires: [],
      registrations: [
        %Alchemy.Plugin.Registration{
          type: :protocol_handlers,
          key: :mxp,
          owner: :mxp,
          module: AlchemyMxp.Handler,
          contract_version: Alchemy.Plugin.contract_version(),
          metadata: []
        }
      ]
    }
  end
end
