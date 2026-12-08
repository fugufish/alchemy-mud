defmodule AlchemyMccp.TestTextSession do
  @moduledoc false
  @behaviour Alchemy.Session

  @impl true
  def init(_connection, _opts), do: {:ok, nil, []}
  @impl true
  def handle_frame({:line, "go"}, state), do: {:ok, state, [{:text, "ok"}]}
  def handle_frame({:line, "bye"}, state), do: {:stop, :normal, state, [{:text, "bye"}]}
  def handle_frame(_, state), do: {:ok, state, []}
end
