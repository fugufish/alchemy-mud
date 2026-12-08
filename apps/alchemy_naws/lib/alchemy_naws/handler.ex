defmodule AlchemyNaws.Handler do
  @moduledoc "Negotiates NAWS and delivers window dimensions to the session."

  @behaviour Alchemy.Protocol.Handler

  alias AlchemyTelnet.QMethod

  @option 31

  @impl true
  def options, do: [@option]

  @impl true
  def init(opts) do
    {q, outs} = QMethod.request(QMethod.new(), :him, @option, :enable)
    {:ok, %{q: q, notify: Keyword.get(opts, :notify)}, outs}
  end

  @impl true
  def negotiate({:timeout, @option} = event, state) do
    {q, us} = QMethod.timeout(state.q, :us, @option)
    {q, him} = QMethod.timeout(q, :him, @option)
    notify(state.notify, event, QMethod.state(q, :him, @option))
    {:ok, %{state | q: q}, us ++ him}
  end

  def negotiate({verb, @option} = event, state) when verb in [:will, :wont, :do, :dont] do
    side = if verb in [:will, :wont], do: :him, else: :us
    accept? = side == :him
    {q, outs} = QMethod.inbound(state.q, event, accept?)
    notify(state.notify, event, QMethod.state(q, side, @option))
    {:ok, %{state | q: q}, outs}
  end

  def negotiate(_event, state), do: {:ok, state, []}

  @impl true
  def decode(
        {:subnegotiation, @option,
         <<width::unsigned-big-integer-size(16), height::unsigned-big-integer-size(16)>>},
        state
      ) do
    if match?({:yes, _}, QMethod.state(state.q, :him, @option)) do
      frame = {:naws, %{width: dimension(width), height: dimension(height)}}
      {:frames, [frame], state}
    else
      {:frames, [], state}
    end
  end

  def decode({:subnegotiation, @option, _payload}, state), do: {:frames, [], state}
  def decode(_event, state), do: {:pass, state}

  @impl true
  def encode(_message, _state), do: :pass

  defp dimension(0), do: :unknown
  defp dimension(value), do: value

  defp notify(nil, _event, _q_state), do: :ok

  defp notify(pid, event, q_state) do
    send(pid, {:alchemy_naws, :negotiated, event, q_state})
    :ok
  end
end
