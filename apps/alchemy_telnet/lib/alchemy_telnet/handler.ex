defmodule AlchemyTelnet.Handler do
  @moduledoc """
  Negotiates the baseline BINARY, SGA and TIMING-MARK options.

  Notify messages for `{:timeout, option}` report the remote (`:him`) side's
  state. Option 6 reports `nil` because it keeps no Q-method state.
  """

  @behaviour Alchemy.Protocol.Handler

  alias AlchemyTelnet.QMethod

  @impl true
  def options, do: [0, 3, 6]

  @impl true
  def init(opts) do
    {q, outs} =
      Enum.reduce(Keyword.get(opts, :offer, []), {QMethod.new(), []}, fn
        {verb, option}, {q, outs} when verb in [:will, :do] and option in [0, 3] ->
          side = if verb == :will, do: :us, else: :him
          {q, more} = QMethod.request(q, side, option, :enable)
          {q, outs ++ more}

        other, _acc ->
          raise ArgumentError,
                "invalid :offer entry #{inspect(other)}; expected {:will | :do, 0 | 3}"
      end)

    {:ok, %{q: q, notify: Keyword.get(opts, :notify)}, outs}
  end

  @impl true
  def negotiate({verb, option} = event, state) when option in [0, 3, 6] do
    side = if verb in [:do, :dont], do: :us, else: :him

    {q, outs} =
      case event do
        {:do, 6} ->
          {state.q, [{:will, 6}, {:wont, 6}]}

        {_, 6} ->
          {state.q, []}

        {:will, 3} ->
          if match?({:wantyes, _}, QMethod.state(state.q, :him, 3)) do
            QMethod.inbound(state.q, event, true)
          else
            {state.q, []}
          end

        {:timeout, opt} ->
          {q, us} = QMethod.timeout(state.q, :us, opt)
          {q, him} = QMethod.timeout(q, :him, opt)
          {q, us ++ him}

        _ ->
          QMethod.inbound(state.q, event, true)
      end

    if state.notify do
      q_state = if option == 6, do: nil, else: QMethod.state(q, side, option)
      send(state.notify, {:alchemy_telnet, :negotiated, event, q_state})
    end

    {:ok, %{state | q: q}, outs}
  end

  def negotiate(_event, state), do: {:ok, state, []}

  @impl true
  def decode(_event, state), do: {:pass, state}

  @impl true
  def encode(_message, _state), do: :pass
end
