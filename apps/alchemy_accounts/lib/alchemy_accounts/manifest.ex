defmodule AlchemyAccounts.Manifest do
  @moduledoc """
  Account credentials.

  This plugin starts no processes. Core loads it only when
  `:alchemy_accounts` is in `:alchemy_runtime, :plugins`.
  """

  @behaviour Alchemy.Plugin

  @doc "Returns the accounts plugin manifest."
  @impl true
  def manifest do
    %Alchemy.Plugin.Manifest{
      id: :accounts,
      version: "0.1.0",
      contract_version: Alchemy.Plugin.contract_version(),
      requires: [],
      migrations: nil
    }
  end
end
