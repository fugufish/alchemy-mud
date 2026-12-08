defmodule AlchemyWeb.Manifest do
  @moduledoc """
  Web plugin manifest. Its sole child, `AlchemyWeb.Supervisor`, owns the
  Bandit-backed HTTP listener that serves `GET /health`.
  """

  @behaviour Alchemy.Plugin

  @impl true
  def manifest do
    %Alchemy.Plugin.Manifest{
      id: :alchemy_web,
      version: "0.1.0",
      contract_version: Alchemy.Plugin.contract_version(),
      requires: [],
      registrations: [],
      children: [AlchemyWeb.Supervisor],
      migrations: nil
    }
  end
end
