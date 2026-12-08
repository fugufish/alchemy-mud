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

  Core already drops a repeated `WILL`, `WONT`, `DO`, or `DONT`. When a
  handler emits `WONT` or `DONT` for a side that was `:yes` at the start of
  that output batch, core also enters `:wantno` and waits for the peer's
  real `DONT` or `WONT`. It has no timer for a disable. When that
  confirmation arrives, core settles the side and passes the verb to the
  owning handler. A refusal from `:no` and a `WILL`/`WONT` pair sent in one
  batch (TIMING-MARK) still settle to `:no` at once.

  So pass every inbound verb, including that confirmation, to `inbound/3`.
  Do not feed a synthetic `DONT` or `WONT` after a disable: the helper
  would leave `:wantno` before the peer answers, and an enable requested
  in the meantime would be lost. While the side waits at `:wantno`, a later
  `request(q, side, option, :enable)` queues `:opposite` and sends nothing.
  The real confirmation then sends the queued enable. Core also records
  requests for that side made through
  `AlchemyCore.Connection.request_option/3`, so the two stay in step.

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

      def negotiate({:request, verb, option}, q) when verb in [:will, :wont] do
        action = if verb == :will, do: :enable, else: :disable
        {q, outs} = AlchemyTelnet.QMethod.request(q, :us, option, action)
        {:ok, q, outs}
      end

      def negotiate({verb, _option} = event, q) when verb in [:will, :wont, :do, :dont] do
        {q, outs} = AlchemyTelnet.QMethod.inbound(q, event, fn _option -> true end)
        {:ok, q, outs}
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
