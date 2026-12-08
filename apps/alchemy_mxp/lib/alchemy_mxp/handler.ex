defmodule AlchemyMxp.Handler do
  @moduledoc "MXP option 91 protocol handler."

  @behaviour Alchemy.Protocol.Handler

  alias AlchemyCore.Telnet.Encoder
  alias AlchemyMxp.Output
  alias AlchemyTelnet.QMethod

  @option 91

  @doc """
  Offers `WILL 91` again after a refusal or disable.

  Returns a three-tuple. A client `DO 91` on the same connection is handled
  by `negotiate/2`, which also emits the MXP-start subnegotiation.
  """
  @spec request_offer(map()) :: {:ok, map(), [Alchemy.Protocol.Handler.negotiation_out()]}
  def request_offer(%{q: q} = state) do
    {q, outs} = QMethod.request(q, :us, @option, :enable)
    {:ok, %{state | q: q}, outs}
  end

  @impl true
  def options, do: [@option]

  @impl true
  def init(_opts) do
    {q, outs} = QMethod.request(QMethod.new(), :us, @option, :enable)
    {:ok, %{q: q}, outs}
  end

  @impl true
  def negotiate({:timeout, @option}, %{q: q} = state) do
    before = QMethod.state(q, :us, @option)
    {q, us_outs} = QMethod.timeout(q, :us, @option)
    {q, him_outs} = QMethod.timeout(q, :him, @option)
    finish_negotiation(state, q, us_outs ++ him_outs, before)
  end

  def negotiate({verb, @option} = event, %{q: q} = state)
      when verb in [:do, :dont, :will, :wont] do
    before = QMethod.state(q, :us, @option)
    {q, outs} = QMethod.inbound(q, event, verb in [:do, :dont])
    {q, outs} = settle_wantno(q, verb, outs)
    finish_negotiation(state, q, outs, before)
  end

  def negotiate(_event, state), do: {:ok, state, [], []}

  @impl true
  def decode({:subnegotiation, @option, _payload}, state), do: {:frames, [], state}
  def decode(_event, state), do: {:pass, state}

  @impl true
  def encode({:mxp, mode, segments}, %{q: q} = state)
      when mode in [:open, :secure, :locked, :reset] and is_list(segments) do
    if proper_list?(segments) and Enum.all?(segments, &valid_segment?/1) do
      active? = match?({:yes, _}, QMethod.state(q, :us, @option))
      bytes = Output.render(mode, segments, active?)
      {:ok, Encoder.escape(bytes), state}
    else
      :pass
    end
  end

  def encode(_message, _state), do: :pass

  defp proper_list?([]), do: true
  defp proper_list?([_head | tail]), do: proper_list?(tail)
  defp proper_list?(_term), do: false

  defp valid_segment?({kind, value}) when kind in [:markup, :text] and is_binary(value),
    do: true

  defp valid_segment?(_segment), do: false

  defp settle_wantno(q, verb, outs) do
    side = if verb in [:do, :dont], do: :us, else: :him

    case QMethod.state(q, side, @option) do
      {:wantno, _queue} ->
        confirm = if side == :us, do: :dont, else: :wont
        {q, more} = QMethod.inbound(q, {confirm, @option}, true)
        {q, outs ++ more}

      _state ->
        {q, outs}
    end
  end

  defp finish_negotiation(state, q, outs, before) do
    after_state = QMethod.state(q, :us, @option)
    state = %{state | q: q}

    cond do
      not match?({:yes, _}, before) and match?({:yes, _}, after_state) ->
        {:ok, state, outs ++ [{:subnegotiation, @option, <<>>}], [{:mxp, :active}]}

      (match?({:yes, _}, before) and not match?({:yes, _}, after_state)) or
          (match?({:wantyes, _}, before) and match?({:no, _}, after_state)) ->
        {:ok, state, outs, [{:mxp, :inactive}]}

      true ->
        {:ok, state, outs, []}
    end
  end
end
