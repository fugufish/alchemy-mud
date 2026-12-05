defmodule AlchemyCore.Session.Noop do
  @moduledoc "Default session until game login is installed."
  @behaviour Alchemy.Session

  @impl true
  def init(_context, _opts), do: {:ok, nil, []}

  @impl true
  def handle_frame(_frame, state), do: {:ok, state, []}
end
