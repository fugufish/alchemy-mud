defmodule AlchemyMccp.Handler do
  @moduledoc """
  Negotiates MCCP2 (COMPRESS2, option 86) with `AlchemyTelnet.QMethod`.

  When a client `DO 86` moves the `:us` side to `{:yes, _}`, the handler
  opens one zlib deflate stream and emits the raw start marker
  `IAC SB 86 IAC SE`. Core sends that marker before it installs the
  `AlchemyMccp.Deflate` transform returned by `output_transform/1`, so every
  later outbound byte is compressed. A `DONT 86` drops the stream from the
  handler; core finishes it, writes the trailer, then sends the `WONT` raw.

  Compression is outbound only. `decode/2` and `encode/2` always pass.
  Options 85 (MCCP1) and 87 (MCCP3) are not owned.
  """

  @behaviour Alchemy.Protocol.Handler

  alias AlchemyTelnet.QMethod

  @option 86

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

    {:ok, %{q: q, notify: notify, z: nil}, outs}
  end

  @impl true
  def negotiate({:do, @option} = event, state) do
    {q, outs} = QMethod.inbound(state.q, event, true)
    notify(state.notify, event, q, :us)

    case QMethod.state(q, :us, @option) do
      {:yes, _queue} ->
        z = state.z || open_stream()
        {:ok, %{state | q: q, z: z}, outs ++ [{:subnegotiation, @option, <<>>}]}

      _other ->
        {:ok, %{state | q: q}, outs}
    end
  end

  def negotiate({:dont, @option} = event, state) do
    # The stream itself lives in the queue's transform state; core finishes
    # and closes it once `output_transform/1` returns nil.
    {q, outs} = QMethod.inbound(state.q, event, true)
    notify(state.notify, event, q, :us)
    {:ok, %{state | q: q, z: nil}, outs}
  end

  def negotiate({verb, @option} = event, state) when verb in [:will, :wont] do
    # MCCP2 never compresses inbound data, so the remote side is refused.
    {q, outs} = QMethod.inbound(state.q, event, false)
    notify(state.notify, event, q, :him)
    {:ok, %{state | q: q}, outs}
  end

  def negotiate({:timeout, @option} = event, state) do
    {q, us_outs} = QMethod.timeout(state.q, :us, @option)
    {q, him_outs} = QMethod.timeout(q, :him, @option)
    notify(state.notify, event, q, :us)
    {:ok, %{state | q: q}, us_outs ++ him_outs}
  end

  def negotiate(_event, state), do: {:ok, state, []}

  @impl true
  def decode(_event, state), do: {:pass, state}

  @impl true
  def encode(_message, _state), do: :pass

  @impl true
  def output_transform(%{z: z}) when is_reference(z), do: {AlchemyMccp.Deflate, %{z: z}}
  def output_transform(_state), do: nil

  defp open_stream do
    z = :zlib.open()
    :ok = :zlib.deflateInit(z)
    z
  end

  defp notify(nil, _event, _q, _side), do: :ok

  defp notify(pid, event, q, side) do
    send(pid, {:alchemy_mccp, :negotiated, event, QMethod.state(q, side, @option)})
  end
end
