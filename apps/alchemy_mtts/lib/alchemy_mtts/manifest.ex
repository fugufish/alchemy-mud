defmodule AlchemyMtts.Manifest do
  @moduledoc """
  Plugin manifest for the MTTS terminal-type handler.

  The plugin id and protocol-handler key are both `:mtts`. The handler owns
  Telnet option 24. `AlchemyTelnet.QMethod` is a library call, not a plugin
  this manifest requires, so `requires` stays empty.
  """

  @behaviour Alchemy.Plugin

  @impl true
  def manifest do
    %Alchemy.Plugin.Manifest{
      id: :mtts,
      version: "0.1.0",
      contract_version: Alchemy.Plugin.contract_version(),
      registrations: [
        %Alchemy.Plugin.Registration{
          type: :protocol_handlers,
          key: :mtts,
          owner: :mtts,
          module: AlchemyMtts.Handler,
          contract_version: Alchemy.Plugin.contract_version(),
          metadata: []
        }
      ]
    }
  end
end
