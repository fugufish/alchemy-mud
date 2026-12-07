defmodule AlchemyCore.Entity.Id do
  @moduledoc """
  Generates app-owned entity IDs as UUIDv7 values, monotonic on this node.
  """

  @doc "Generates a UUIDv7 entity ID that sorts after earlier IDs from this node."
  @spec generate() :: String.t()
  def generate, do: Ecto.UUID.generate(version: 7, precision: :monotonic)
end
