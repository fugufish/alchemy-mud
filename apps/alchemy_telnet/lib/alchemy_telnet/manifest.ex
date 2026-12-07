defmodule AlchemyTelnet.Manifest do
  @moduledoc "Baseline Telnet option plugin."

  @behaviour Alchemy.Plugin

  @impl true
  def manifest do
    %Alchemy.Plugin.Manifest{
      id: :telnet,
      version: "0.1.0",
      contract_version: Alchemy.Plugin.contract_version(),
      registrations: [
        %Alchemy.Plugin.Registration{
          type: :protocol_handlers,
          key: :telnet_baseline,
          owner: :telnet,
          module: AlchemyTelnet.Handler,
          contract_version: Alchemy.Plugin.contract_version(),
          metadata: []
        }
      ]
    }
  end
end
