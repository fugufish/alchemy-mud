defmodule AlchemyCore.Entity.Id do
  @moduledoc """
  Generates app-owned entity IDs as UUIDv7 values, monotonic on this node.
  """

  def generate, do: Ecto.UUID.generate(version: 7, precision: :monotonic)
end
