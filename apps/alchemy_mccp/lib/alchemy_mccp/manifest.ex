defmodule AlchemyMccp.Manifest do
  @moduledoc "Mud Client Compression Protocol v2 (option 86) protocol plugin."

  @behaviour Alchemy.Plugin

  @impl true
  def manifest do
    %Alchemy.Plugin.Manifest{
      id: :mccp,
      version: "0.1.0",
      contract_version: Alchemy.Plugin.contract_version(),
      registrations: [
        %Alchemy.Plugin.Registration{
          type: :protocol_handlers,
          key: :mccp,
          owner: :mccp,
          module: AlchemyMccp.Handler,
          contract_version: Alchemy.Plugin.contract_version(),
          metadata: []
        }
      ]
    }
  end
end
