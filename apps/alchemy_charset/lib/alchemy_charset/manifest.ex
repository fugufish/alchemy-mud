defmodule AlchemyCharset.Manifest do
  @moduledoc "Telnet CHARSET (RFC 2066, option 42) protocol plugin."

  @behaviour Alchemy.Plugin

  @impl true
  def manifest do
    %Alchemy.Plugin.Manifest{
      id: :charset,
      version: "0.1.0",
      contract_version: Alchemy.Plugin.contract_version(),
      requires: [],
      registrations: [
        %Alchemy.Plugin.Registration{
          type: :protocol_handlers,
          key: :charset,
          owner: :charset,
          module: AlchemyCharset.Handler,
          contract_version: Alchemy.Plugin.contract_version(),
          metadata: []
        }
      ]
    }
  end
end
