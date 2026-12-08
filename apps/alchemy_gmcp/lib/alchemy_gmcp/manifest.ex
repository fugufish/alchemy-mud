defmodule AlchemyGmcp.Manifest do
  @moduledoc "GMCP Telnet option 201 plugin."

  @behaviour Alchemy.Plugin

  @impl true
  def manifest do
    %Alchemy.Plugin.Manifest{
      id: :gmcp,
      version: "0.1.0",
      contract_version: Alchemy.Plugin.contract_version(),
      registrations: [
        %Alchemy.Plugin.Registration{
          type: :protocol_handlers,
          key: :gmcp,
          owner: :gmcp,
          module: AlchemyGmcp.Handler,
          contract_version: Alchemy.Plugin.contract_version(),
          metadata: []
        }
      ]
    }
  end
end
