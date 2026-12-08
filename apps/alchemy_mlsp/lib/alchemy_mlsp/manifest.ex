defmodule AlchemyMlsp.Manifest do
  @moduledoc """
  Plugin manifest for the MSLP (MUD Server Link Protocol) plugin.

  The plugin id is `:mlsp`. MSLP links are plain output bytes sent over an
  existing connection, so the plugin registers nothing, owns no Telnet option
  and requires no plugin: `registrations`, `requires` and `children` are all
  empty.
  """

  @behaviour Alchemy.Plugin

  @impl true
  def manifest do
    %Alchemy.Plugin.Manifest{
      id: :mlsp,
      version: "0.1.0",
      contract_version: Alchemy.Plugin.contract_version(),
      registrations: []
    }
  end
end
