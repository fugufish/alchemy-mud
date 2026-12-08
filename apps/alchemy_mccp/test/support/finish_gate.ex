defmodule AlchemyMccp.TestFinishGate do
  @moduledoc false
  @behaviour Alchemy.Protocol.Handler
  @option 210

  @impl true
  def options, do: [@option]
  @impl true
  def init(opts), do: {:ok, %{active: false, notify: Keyword.get(opts, :notify)}, []}
  @impl true
  def negotiate({:do, @option}, state), do: {:ok, %{state | active: true}, [{:will, @option}]}
  def negotiate({:dont, @option}, state), do: {:ok, %{state | active: false}, []}
  def negotiate(_event, state), do: {:ok, state, []}
  @impl true
  def decode(_event, state), do: {:pass, state}
  @impl true
  def encode(_message, _state), do: :pass
  @impl true
  def output_transform(%{active: true, notify: notify}),
    do: {AlchemyMccp.TestFinish, %{calls: 0, notify: notify}}

  def output_transform(%{active: false}), do: nil
end

defmodule AlchemyMccp.TestFinish do
  @moduledoc false

  # No @behaviour: finish/1 is not a Transform callback until core adds it,
  # and once it is optional an @impl here would still have to match exactly.
  def transform(bytes, state), do: {["[", bytes, "]"], state}

  def finish(%{calls: calls} = state) do
    if state.notify, do: send(state.notify, {:finished, calls + 1})
    trailer = if calls == 0, do: <<1, 2, 3>>, else: []
    {trailer, %{state | calls: calls + 1}}
  end
end
