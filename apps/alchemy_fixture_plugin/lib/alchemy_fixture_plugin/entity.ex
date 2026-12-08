defmodule AlchemyFixturePlugin.Entity do
  @moduledoc """
  Fixture entity for the fixture plugin's `:entity_types` registration.

  `init/1` stores the attach data and does not read the database.
  """

  @behaviour Alchemy.Entity

  @impl true
  def init(attach_data), do: {:ok, attach_data}

  @impl true
  def handle_event(_event, state), do: {:ok, :ok, state}

  @impl true
  def terminate(_reason, _state), do: :ok
end
