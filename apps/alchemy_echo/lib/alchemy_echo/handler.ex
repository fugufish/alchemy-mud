defmodule AlchemyEcho.Handler do
  @moduledoc """
  Negotiates Telnet ECHO (option 1) for one connection.

  Every option-1 transition goes through `AlchemyTelnet.QMethod`. The local
  side is the only one this plugin enables. `{:request, :will, 1}` and
  `{:request, :wont, 1}` are `QMethod.request/4`. Inbound verbs are
  `QMethod.inbound/3`. A disable stays at `:wantno` until the peer's real
  `DONT`; this handler does not feed a synthetic confirmation.

  `:accept_do?` defaults to `false` and is consulted only for an unsolicited
  `DO 1`. An outstanding server offer is confirmed by Q-method without that
  policy. `WILL 1` is always refused. `:offer` may list `{:will, 1}`; any
  other entry fails at `init/1`.

  Option-1 events notify `{:alchemy_echo, :negotiated, event, q_state}`.
  `decode/2` and `encode/2` pass data through unchanged.
  """

  @behaviour Alchemy.Protocol.Handler

  alias AlchemyTelnet.QMethod

  @impl true
  def options, do: [1]

  @impl true
  def init(opts) do
    {q, outs} = offer(opts)

    state = %{
      q: q,
      notify: Keyword.get(opts, :notify),
      accept_do?: Keyword.get(opts, :accept_do?, false)
    }

    {:ok, state, outs}
  end

  @impl true
  def negotiate(event, state) do
    case event do
      {:request, verb, 1} when verb in [:will, :wont] ->
        action = if verb == :will, do: :enable, else: :disable
        {q, outs} = QMethod.request(state.q, :us, 1, action)
        reply(event, :us, %{state | q: q}, outs)

      {:request, verb, 1} when verb in [:do, :dont] ->
        reply(event, :him, state, [])

      {:timeout, 1} ->
        # The negotiation timer covers only our local offer. :wantno has no
        # timer and waits for the peer's DONT.
        {q, outs} = QMethod.timeout(state.q, :us, 1)
        reply(event, :us, %{state | q: q}, outs)

      {verb, 1} when verb in [:do, :dont] ->
        {q, outs} = QMethod.inbound(state.q, event, state.accept_do?)
        reply(event, :us, %{state | q: q}, outs)

      {verb, 1} when verb in [:will, :wont] ->
        {q, outs} = QMethod.inbound(state.q, event, false)
        reply(event, :him, %{state | q: q}, outs)

      _other ->
        {:ok, state, []}
    end
  end

  @impl true
  def decode(_event, state), do: {:pass, state}

  @impl true
  def encode(_message, _state), do: :pass

  defp offer(opts) do
    Enum.reduce(Keyword.get(opts, :offer, []), {QMethod.new(), []}, fn
      {:will, 1}, {q, outs} ->
        {q, more} = QMethod.request(q, :us, 1, :enable)
        {q, outs ++ more}

      other, _acc ->
        raise ArgumentError, "invalid :offer entry #{inspect(other)}; expected {:will, 1}"
    end)
  end

  defp reply(event, side, state, outs) do
    if state.notify do
      send(state.notify, {:alchemy_echo, :negotiated, event, QMethod.state(state.q, side, 1)})
    end

    {:ok, state, outs}
  end
end
