defmodule AlchemyEor.TestPromptSession do
  @behaviour Alchemy.Session

  @impl true
  def init(_connection, _opts), do: {:ok, nil, []}
  @impl true
  def handle_frame({:line, "go"}, state), do: {:ok, state, [{:prompt, ">"}]}
  def handle_frame(_, state), do: {:ok, state, []}
end
