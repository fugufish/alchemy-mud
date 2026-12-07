defmodule AlchemyCharset.Handler do
  @moduledoc """
  Negotiates Telnet CHARSET (RFC 2066, option 42).

  `init/1` offers both directions (`WILL 42`, then `DO 42`). When the peer's
  `DO` enables our side, `negotiate/2` sends one `REQUEST` listing `UTF-8`
  then `US-ASCII`. A peer `REQUEST` is answered once the peer's side is
  enabled. Translation tables are declined.

  A finished exchange becomes one session frame:
  `{:charset, %{status: :agreed, name: "UTF-8" | "US-ASCII"}}` or
  `{:charset, %{status: :rejected, name: nil}}`. No frame means the charset
  is still unknown.

  `decode/2` cannot return wire output, so replies to peer subnegotiations
  go through one replier process per connection, which pushes
  `{:charset_reply, payload}` back to the connection in order.

  Options: `notify: pid` receives
  `{:alchemy_charset, :negotiated, event, %{us: state, him: state}}`.
  """

  @behaviour Alchemy.Protocol.Handler

  alias AlchemyCore.Telnet.Encoder
  alias AlchemyTelnet.QMethod

  @charset 42

  @request 1
  @accepted 2
  @rejected 3
  @ttable_is 4
  @ttable_rejected 5

  @preferred ["UTF-8", "US-ASCII"]
  @request_payload <<@request, 32, "UTF-8", 32, "US-ASCII">>

  @impl true
  def options, do: [@charset]

  @impl true
  def init(opts) do
    q = QMethod.new()
    {q, will} = QMethod.request(q, :us, @charset, :enable)
    {q, do_} = QMethod.request(q, :him, @charset, :enable)

    state = %{
      q: q,
      notify: Keyword.get(opts, :notify),
      replier: start_replier(self()),
      request: :none,
      agreed: nil
    }

    {:ok, state, will ++ do_}
  end

  @impl true
  def negotiate({:timeout, @charset} = event, state) do
    {us_before, _queue} = QMethod.state(state.q, :us, @charset)
    {q, us} = QMethod.timeout(state.q, :us, @charset)
    {q, him} = QMethod.timeout(q, :him, @charset)

    request = if us_before in [:wantyes, :wantno], do: :none, else: state.request

    state = %{state | q: q, request: request}
    notify(state, event)
    {:ok, state, us ++ him}
  end

  def negotiate({verb, @charset} = event, state) when verb in [:will, :wont, :do, :dont] do
    {q, outs} = QMethod.inbound(state.q, event, true)

    {request, outs} =
      case {verb, QMethod.state(q, :us, @charset), state.request} do
        {:dont, _us, _request} ->
          {:none, outs}

        {:do, {:yes, _queue}, :none} ->
          {:outstanding, outs ++ [{:subnegotiation, @charset, @request_payload}]}

        {_verb, _us, request} ->
          {request, outs}
      end

    state = %{state | q: q, request: request}
    notify(state, event)
    {:ok, state, outs}
  end

  def negotiate(_event, state), do: {:ok, state, []}

  @impl true
  def decode({:subnegotiation, @charset, payload}, state) do
    {frames, state} = subnegotiation(payload, state)
    {:frames, frames, state}
  end

  def decode(_event, state), do: {:pass, state}

  @impl true
  def encode({:charset_reply, payload}, state) do
    {:ok, Encoder.command(:subnegotiation, {@charset, payload}), state}
  end

  def encode(_message, _state), do: :pass

  defp subnegotiation(<<@request, rest::binary>>, state) do
    peer_request(rest, state)
  end

  defp subnegotiation(<<@accepted, name::binary>>, %{request: :outstanding} = state)
       when name in @preferred do
    agreed(name, %{state | request: :settled})
  end

  defp subnegotiation(<<@rejected>>, %{request: :outstanding} = state) do
    rejected(%{state | request: :settled})
  end

  defp subnegotiation(<<@ttable_is, _table::binary>>, state) do
    reply(state, <<@ttable_rejected>>)

    case state.request do
      :outstanding -> rejected(%{state | request: :settled})
      _other -> {[], state}
    end
  end

  defp subnegotiation(_payload, state), do: {[], state}

  defp peer_request(body, state) do
    with {:yes, _queue} <- QMethod.state(state.q, :him, @charset),
         {:ok, tokens} <- parse_list(body) do
      answer_peer(tokens, state)
    else
      _ -> {[], state}
    end
  end

  # While our own REQUEST is open, RFC 2066 has the server reject the peer's.
  defp answer_peer(_tokens, %{request: :outstanding} = state) do
    reply(state, <<@rejected>>)
    {[], state}
  end

  defp answer_peer(tokens, state) do
    case Enum.find_value(tokens, &match_preferred/1) do
      {token, name} ->
        reply(state, <<@accepted, token::binary>>)
        agreed(name, state)

      nil ->
        reply(state, <<@rejected>>)
        rejected(state)
    end
  end

  defp match_preferred(token) do
    folded = String.downcase(token)

    Enum.find_value(@preferred, fn name ->
      if String.downcase(name) == folded, do: {token, name}
    end)
  end

  defp parse_list(body) do
    with {:ok, rest} <- strip_ttable(body),
         <<sep, list::binary>> when sep in 0x20..0x7E <- rest,
         tokens = String.split(list, <<sep>>, trim: true),
         true <- Enum.all?(tokens, &token?/1) do
      {:ok, tokens}
    else
      _ -> :error
    end
  end

  # A leading `[TTABLE]` marker plus its version byte only says the peer
  # would accept a translation table. The list after it is a normal list.
  defp strip_ttable(<<marker::binary-size(9), rest::binary>> = body) do
    if String.valid?(marker) and String.downcase(marker) == "[ttable ]" do
      case rest do
        <<_version, list::binary>> -> {:ok, list}
        <<>> -> :error
      end
    else
      {:ok, body}
    end
  end

  defp strip_ttable(body), do: {:ok, body}

  defp token?(token),
    do: for(<<byte <- token>>, reduce: true, do: (acc -> acc and byte in 0x21..0x7E))

  defp agreed(name, state) do
    {[{:charset, %{status: :agreed, name: name}}], %{state | agreed: name}}
  end

  defp rejected(state), do: {[{:charset, %{status: :rejected, name: nil}}], state}

  defp reply(state, payload), do: send(state.replier, {:reply, payload})

  defp notify(%{notify: nil}, _event), do: :ok

  defp notify(state, event) do
    send(
      state.notify,
      {:alchemy_charset, :negotiated, event,
       %{us: QMethod.state(state.q, :us, @charset), him: QMethod.state(state.q, :him, @charset)}}
    )
  end

  # The replier is not linked: it watches the connection and exits with it,
  # and its own crash cannot take the socket down.
  defp start_replier(conn) do
    spawn(fn -> replier_loop(conn, Process.monitor(conn)) end)
  end

  defp replier_loop(conn, ref) do
    receive do
      {:reply, payload} ->
        _ = AlchemyCore.Connection.push(conn, {:charset_reply, payload})
        replier_loop(conn, ref)

      {:DOWN, ^ref, :process, _pid, _reason} ->
        :ok
    end
  end
end
