defmodule AlchemyWorld.Entity do
  @moduledoc """
  Entity callback for every world hierarchy type.

  World, area, zone, and room share this module. `init/1` keeps the attach
  data supplied by spawn and does not read the database. Spawn commits the
  durable row before `init/1` runs, and a failed commit detaches the branch,
  so this callback must not query those rows.
  """

  @behaviour Alchemy.Entity

  @impl true
  def init(attach_data), do: {:ok, attach_data}

  @impl true
  def handle_event(_event, state), do: {:ok, :ok, state}

  @impl true
  def terminate(_reason, _state), do: :ok
end
