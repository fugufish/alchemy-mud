defmodule AlchemyEor.Handler do
  @moduledoc """
  Negotiates Telnet End of Record (option 25) with `AlchemyTelnet.QMethod`.

  `encode/2` claims a `{:prompt, iodata}` only while the `:us` side is
  `{:yes, _}`. It NVT-encodes that text once, then appends raw `IAC EOR`.
  Every other message, including ordinary text, returns `:pass` so core can
  try another handler or its fallback encoding.
  """

  @behaviour Alchemy.Protocol.Handler

  alias AlchemyCore.Telnet.Encoder
  alias AlchemyTelnet.QMethod

  @option 25
  @iac_eor <<255, 239>>

  @impl true
  def options, do: [@option]

  @impl true
  def init(opts) do
    notify = Keyword.get(opts, :notify)

    {q, outs} =
      if Keyword.get(opts, :offer, true) do
        QMethod.request(QMethod.new(), :us, @option, :enable)
      else
        {QMethod.new(), []}
      end

    {:ok, %{q: q, notify: notify}, outs}
  end

  @impl true
  def negotiate({verb, @option} = event, state) when verb in [:do, :dont] do
    apply_inbound(event, state, true)
  end

  def negotiate({verb, @option} = event, state) when verb in [:will, :wont] do
    # An unsolicited client WILL is refused. `:him` is never offered.
    apply_inbound(event, state, false)
  end

  def negotiate({:timeout, @option} = event, state) do
    {q, us_outs} = QMethod.timeout(state.q, :us, @option)
    {q, him_outs} = QMethod.timeout(q, :him, @option)
    notify(state.notify, event, q, :us)
    {:ok, %{state | q: q}, us_outs ++ him_outs}
  end

  def negotiate(_event, state), do: {:ok, state, []}

  @doc """
  Offers `WILL 25` again after a refusal or disable.

  From `:no` the helper returns `{:will, 25}`. From `:yes` or `:wantyes` it
  returns no negotiation output. The caller must emit the returned output;
  the running connection does not expose a renegotiation entry point.
  """
  @spec request_offer(map()) :: {:ok, map(), [Alchemy.Protocol.Handler.negotiation_out()]}
  def request_offer(%{q: q} = state) do
    {q, outs} = QMethod.request(q, :us, @option, :enable)
    {:ok, %{state | q: q}, outs}
  end

  @impl true
  def decode(_event, state), do: {:pass, state}

  @impl true
  def encode({:prompt, text}, %{q: q} = state) do
    case QMethod.state(q, :us, @option) do
      {:yes, _queue} ->
        {:ok, [Encoder.escape(text), @iac_eor], state}

      _other ->
        :pass
    end
  end

  def encode(_message, _state), do: :pass

  defp apply_inbound({verb, _} = event, state, accept?) do
    {q, outs} = QMethod.inbound(state.q, event, accept?)
    notify(state.notify, event, q, side(verb))
    {:ok, %{state | q: q}, outs}
  end

  defp side(verb) when verb in [:do, :dont], do: :us
  defp side(verb) when verb in [:will, :wont], do: :him

  defp notify(nil, _event, _q, _side), do: :ok

  defp notify(pid, event, q, side) do
    send(pid, {:alchemy_eor, :negotiated, event, QMethod.state(q, side, @option)})
  end
end
