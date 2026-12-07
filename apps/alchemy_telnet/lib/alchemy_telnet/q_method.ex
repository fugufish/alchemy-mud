defmodule AlchemyTelnet.QMethod do
  @moduledoc """
  Pure RFC 1143 Q-method state for Telnet option negotiation.

  A sibling protocol handler keeps one `t` from `new/0` in its connection
  state and asks this module what to send. The module starts no process,
  touches no socket, and names no particular option. Each `{side, option}`
  pair is independent, so one `t` can track several options.

  `:us` is the side we `WILL` or `WONT`; the peer answers `DO` or `DONT`.
  `:him` is the side we `DO` or `DONT`; the peer answers `WILL` or `WONT`.
  A side is `:no`, `:yes`, `:wantno`, or `:wantyes`. While `:wantno` or
  `:wantyes` is outstanding, the queue is `:empty` or `:opposite`.
  `:opposite` records a later request for the other outcome, held until the
  current negotiation finishes. `request/4` and `inbound/3` follow the
  RFC 1143 section 7 tables, including that queue bit. A verb that confirms
  the current state produces no reply, and one event produces at most one
  reply.

  `accept?` is consulted only when the peer asks to enable an option that
  is `:no`. Pass `true`, `false`, or a function `(option -> boolean)`.

  `timeout/3` covers an unanswered `:wantyes`. RFC 1143 has no timer. The
  side becomes `{:no, :empty}` and nothing is sent. `:yes` and `:no` are
  left as they are.

  ## Calling this from a sibling handler

  Core already drops a repeated `WILL`, `WONT`, `DO`, or `DONT`. It has no
  `:wantno` state. Every outbound `WONT` or `DONT` is settled at once: core
  moves that side to `:no` when it sends the verb, drops the peer's
  confirming `DONT` or `WONT` without calling the handler, and never starts
  a timer for a disable.

  Settle `:wantno` in the same callback that produced it. Call `inbound/3`
  with `DONT` for `:us` or `WONT` for `:him`. Do this after
  `request(q, side, option, :disable)`, and after `inbound/3` turns
  `{:wantyes, :opposite}` into `:wantno` on a positive verb. When the queue
  is `:opposite`, that same call sends the queued enable.

  `{:timeout, option}` does not name a side, and `timeout/3` leaves `:yes`
  and `:no` unchanged, so a handler can call it once per side. Calling it
  for both sides can reset a side core is still waiting on when the two
  timers started at different times.

      def init(_opts), do: {:ok, AlchemyTelnet.QMethod.new(), []}

      def negotiate({:timeout, option}, q) do
        {q, us} = AlchemyTelnet.QMethod.timeout(q, :us, option)
        {q, him} = AlchemyTelnet.QMethod.timeout(q, :him, option)
        {:ok, q, us ++ him}
      end

      def negotiate({verb, _option} = event, q) when verb in [:will, :wont, :do, :dont] do
        {q, outs} = AlchemyTelnet.QMethod.inbound(q, event, fn _option -> true end)
        {q, outs} = finish_wantno(q, event, outs)
        {:ok, q, outs}
      end

      def request_disable(q, side, option) do
        {q, outs} = AlchemyTelnet.QMethod.request(q, side, option, :disable)
        finish_wantno(q, side, option, outs)
      end

      defp finish_wantno(q, {verb, option}, outs) do
        side = if verb in [:do, :dont], do: :us, else: :him
        finish_wantno(q, side, option, outs)
      end

      defp finish_wantno(q, side, option, outs) do
        case AlchemyTelnet.QMethod.state(q, side, option) do
          {:wantno, _queue} ->
            confirm = if(side == :us, do: :dont, else: :wont)
            {q, more} = AlchemyTelnet.QMethod.inbound(q, {confirm, option}, true)
            {q, outs ++ more}

          _state ->
            {q, outs}
        end
      end
  """

  @type state :: :no | :yes | :wantno | :wantyes
  @type queue :: :empty | :opposite
  @type side :: :us | :him
  @type out :: {:will | :wont | :do | :dont, 0..255}
  @opaque t :: %{optional({side(), 0..255}) => {state(), queue()}}

  @doc "An empty machine. Every side of every option starts `{:no, :empty}`."
  @spec new() :: t()
  def new, do: %{}

  @doc "The Q-method state and queue for one side of one option."
  @spec state(t(), side(), 0..255) :: {state(), queue()}
  def state(q, side, option) when side in [:us, :him] and option in 0..255 do
    Map.get(q, {side, option}, {:no, :empty})
  end

  @doc """
  Asks to enable or disable one side of one option.

  The ask is sent only from `:no` (enable) or `:yes` (disable). During
  `:wantyes` or `:wantno`, an ask for the other outcome is stored as
  `:opposite` and is not sent yet. Asking again for the outcome already
  being negotiated clears `:opposite`.
  """
  @spec request(t(), side(), 0..255, :enable | :disable) :: {t(), [out()]}
  def request(q, side, option, action)
      when side in [:us, :him] and option in 0..255 and action in [:enable, :disable] do
    {next, outs} = on_request(state(q, side, option), action, side, option)
    {put(q, side, option, next), outs}
  end

  @doc """
  Applies one inbound `WILL`, `WONT`, `DO`, or `DONT`.

  `WILL` and `WONT` update `:him`. `DO` and `DONT` update `:us`.
  """
  @spec inbound(t(), {:will | :wont | :do | :dont, 0..255}, boolean() | (0..255 -> boolean())) ::
          {t(), [out()]}
  def inbound(q, {verb, option}, accept?)
      when verb in [:will, :wont, :do, :dont] and option in 0..255 and
             (is_boolean(accept?) or is_function(accept?, 1)) do
    side = side(verb)
    current = state(q, side, option)

    {next, outs} =
      if verb in [:will, :do] do
        on_positive(current, side, option, accept?)
      else
        on_negative(current, side, option)
      end

    {put(q, side, option, next), outs}
  end

  @doc """
  Gives up on an unanswered `:wantyes`.

  The side becomes `{:no, :empty}` and no verb is returned. `:yes` and
  `:no` are unchanged. `:wantno` is cleared too, and a queued `:opposite`
  is discarded, so finish a disable with `inbound/3` in the same callback.
  """
  @spec timeout(t(), side(), 0..255) :: {t(), [out()]}
  def timeout(q, side, option) when side in [:us, :him] and option in 0..255 do
    case state(q, side, option) do
      {want, _queue} when want in [:wantyes, :wantno] ->
        {put(q, side, option, {:no, :empty}), []}

      _current ->
        {q, []}
    end
  end

  # Peer agrees to, or asks for, enable. `accept?` matters only from `:no`.
  defp on_positive({:no, _queue}, side, option, accept?) do
    if agrees?(accept?, option) do
      {{:yes, :empty}, [{enable(side), option}]}
    else
      {{:no, :empty}, [{disable(side), option}]}
    end
  end

  defp on_positive({:yes, _queue}, _side, _option, _accept?), do: {{:yes, :empty}, []}

  # DONT answered by WILL. Send nothing.
  defp on_positive({:wantno, :empty}, _side, _option, _accept?), do: {{:no, :empty}, []}

  # DONT answered by WILL, and enable was already queued, so end at YES.
  defp on_positive({:wantno, :opposite}, _side, _option, _accept?), do: {{:yes, :empty}, []}

  # Our outstanding enable is the peer's answer. No second reply.
  defp on_positive({:wantyes, :empty}, _side, _option, _accept?), do: {{:yes, :empty}, []}

  defp on_positive({:wantyes, :opposite}, side, option, _accept?) do
    {{:wantno, :empty}, [{disable(side), option}]}
  end

  defp on_negative({:no, _queue}, _side, _option), do: {{:no, :empty}, []}

  defp on_negative({:yes, _queue}, side, option), do: {{:no, :empty}, [{disable(side), option}]}

  defp on_negative({:wantno, :empty}, _side, _option), do: {{:no, :empty}, []}

  defp on_negative({:wantno, :opposite}, side, option) do
    {{:wantyes, :empty}, [{enable(side), option}]}
  end

  # Our enable was refused.
  defp on_negative({:wantyes, :empty}, _side, _option), do: {{:no, :empty}, []}

  # Refused into `:no`, which the queued disable already asked for.
  defp on_negative({:wantyes, :opposite}, _side, _option), do: {{:no, :empty}, []}

  defp on_request({:no, _queue}, :enable, side, option) do
    {{:wantyes, :empty}, [{enable(side), option}]}
  end

  defp on_request({:yes, _queue}, :enable, _side, _option), do: {{:yes, :empty}, []}
  defp on_request({:wantno, :empty}, :enable, _side, _option), do: {{:wantno, :opposite}, []}
  defp on_request({:wantno, :opposite}, :enable, _side, _option), do: {{:wantno, :opposite}, []}
  defp on_request({:wantyes, :empty}, :enable, _side, _option), do: {{:wantyes, :empty}, []}
  defp on_request({:wantyes, :opposite}, :enable, _side, _option), do: {{:wantyes, :empty}, []}

  defp on_request({:no, _queue}, :disable, _side, _option), do: {{:no, :empty}, []}

  defp on_request({:yes, _queue}, :disable, side, option) do
    {{:wantno, :empty}, [{disable(side), option}]}
  end

  defp on_request({:wantno, :empty}, :disable, _side, _option), do: {{:wantno, :empty}, []}
  defp on_request({:wantno, :opposite}, :disable, _side, _option), do: {{:wantno, :empty}, []}
  defp on_request({:wantyes, :empty}, :disable, _side, _option), do: {{:wantyes, :opposite}, []}

  defp on_request({:wantyes, :opposite}, :disable, _side, _option),
    do: {{:wantyes, :opposite}, []}

  defp agrees?(accept?, _option) when is_boolean(accept?), do: accept?

  defp agrees?(accept?, option) when is_function(accept?, 1) do
    case accept?.(option) do
      result when is_boolean(result) ->
        result

      other ->
        raise ArgumentError, "accept? must return a boolean, got: #{inspect(other)}"
    end
  end

  defp side(:do), do: :us
  defp side(:dont), do: :us
  defp side(:will), do: :him
  defp side(:wont), do: :him

  defp enable(:us), do: :will
  defp enable(:him), do: :do
  defp disable(:us), do: :wont
  defp disable(:him), do: :dont

  defp put(q, side, option, next), do: Map.put(q, {side, option}, next)
end
