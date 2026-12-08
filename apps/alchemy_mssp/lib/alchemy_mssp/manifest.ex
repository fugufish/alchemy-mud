defmodule AlchemyMssp.Manifest do
  @moduledoc "MSSP protocol plugin."

  @behaviour Alchemy.Plugin

  @impl true
  def manifest do
    %Alchemy.Plugin.Manifest{
      id: :mssp,
      version: "0.1.0",
      contract_version: Alchemy.Plugin.contract_version(),
      registrations: [
        %Alchemy.Plugin.Registration{
          type: :protocol_handlers,
          key: :mssp,
          owner: :mssp,
          module: AlchemyMssp.Handler,
          contract_version: Alchemy.Plugin.contract_version(),
          metadata: []
        }
      ],
      children: [AlchemyMssp.StartTime]
    }
  end
end
