defmodule AlchemyCore.Connection.Negotiation do
  @moduledoc """
  Telnet option negotiation for one connection.

  Each option has a local side (we send `WILL`/`WONT`, the client answers
  `DO`/`DONT`) and a remote side (we send `DO`/`DONT`, the client answers
  `WILL`/`WONT`). Each side is `:no`, `:yes`, `:wantyes` (we offered and are
  waiting), `:wantno` (we sent a disable from an already-`:yes` side and are
  waiting for the peer's confirmation) or `:requested` (the client asked and
  the owning handler is deciding). A handler `WONT` or `DONT` enters
  `:wantno` only when that side was `:yes` at the start of the output batch.
  A disable reached inside the batch, including TIMING-MARK's `WILL` then
  `WONT`, still settles to `:no` at once. `:wantno` has no timer. While it
  is outstanding, an internal queue of `:empty` or `:opposite` records a
  later request for the other outcome. `options/1` exposes the state atom
  only. Following RFC 1143, a verb that would not change the state is never
  sent and an inbound verb that confirms the current state is ignored, so
  negotiation cannot loop.

  Every offer arms its own timer of `timeout_ms`. A reply cancels it; inbound
  data never touches it. When it fires the option is refused and the owning
  handler receives `{:timeout, option}`.

  Functions return the updated handler list and a list of output operations,
  applied in order by the connection:

    * `{:send, iodata}` - bytes to enqueue under the transform active then
    * `{:transform, nil | {module, state}}` - the transform for later bytes
    * `{:frames, [frame]}` - session frames a handler returned from
      `negotiate/2`, delivered after every earlier op

  After each `negotiate/2` call the call's own output is emitted first, then
  the handler's optional `output_transform/1` is consulted. So the reply that
  accepts an option is never transformed by the transform it enables, and a
  `DONT`/`WONT` reply whose call clears the transform follows that clear. Frames
  from a four-element `{:ok, state, outs, frames}` reply come last.
  """

  alias AlchemyCore.Telnet.Encoder

  defstruct owners: %{},
            local: %{},
            remote: %{},
            queues: %{},
            timers: %{},
            timeout_ms: nil,
            transform_owner: nil

  @type side :: :local | :remote
  @type handlers :: [{module(), term()}]
  @type op ::
          {:send, iodata()} | {:transform, nil | {module(), term()}} | {:frames, [term()]}
  @type t :: %__MODULE__{}

  @doc "Builds the negotiation state; the first handler listing an option owns it."
  @spec new(handlers(), pos_integer()) :: t()
  def new(handlers, timeout_ms) do
    owners =
      handlers
      |> Enum.with_index()
      |> Enum.reduce(%{}, fn {{module, _}, index}, owners ->
        Enum.reduce(module.options(), owners, &Map.put_new(&2, &1, index))
      end)

    %__MODULE__{owners: owners, timeout_ms: timeout_ms}
  end

  @doc "Emits the negotiation output a handler returned from `init/1`."
  @spec emit(t(), [Alchemy.Protocol.Handler.negotiation_out()]) :: {t(), [op()]}
  def emit(neg, outs) do
    # One snapshot for the whole batch. A `:yes` reached by an earlier verb
    # in this batch must not turn a following disable into `:wantno`.
    snapshot = %{local: neg.local, remote: neg.remote}
    {neg, ops} = Enum.reduce(outs, {neg, []}, &emit_one(&1, &2, snapshot))
    {neg, Enum.reverse(ops)}
  end

  @doc """
  Delivers `{:request, verb, option}` to the first handler that owns `option`
  and applies that handler's negotiation output.

  When that side is `:wantno`, a positive verb records the internal
  `:opposite` queue and a negative verb clears it, both before the handler
  runs. The handler may record the same request and return no verb, so the
  queue cannot be inferred from output. Returns `{:error, :unowned_option}`
  when no handler lists `option`.
  """
  @spec request(t(), handlers(), :will | :wont | :do | :dont, byte()) ::
          {:ok, t(), handlers(), [op()]} | {:error, :unowned_option}
  def request(neg, handlers, verb, option) when verb in [:will, :wont, :do, :dont] do
    case Map.fetch(neg.owners, option) do
      :error ->
        {:error, :unowned_option}

      {:ok, index} ->
        neg = remember_request(neg, side_of(verb), option, verb)
        {neg, handlers, ops} = call(neg, handlers, index, {:request, verb, option}, [])
        {:ok, neg, handlers, ops}
    end
  end

  @doc "Handles an inbound `WILL`/`WONT`/`DO`/`DONT` from the client."
  @spec inbound(t(), handlers(), {:will | :wont | :do | :dont, byte()}) ::
          {t(), handlers(), [op()]}
  def inbound(neg, handlers, {verb, option} = event) do
    side = if verb in [:do, :dont], do: :local, else: :remote
    positive? = verb in [:do, :will]

    case Map.fetch(neg.owners, option) do
      :error when positive? ->
        {neg, handlers, [{:send, Encoder.command(negative(side), option)}]}

      :error ->
        {neg, handlers, []}

      {:ok, index} ->
        owned(neg, handlers, index, side, positive?, event)
    end
  end

  @doc "Handles a fired negotiation timer; stale timers are ignored."
  @spec timeout(t(), handlers(), side(), byte(), reference()) :: {t(), handlers(), [op()]}
  def timeout(neg, handlers, side, option, token) do
    with {_timer, ^token} <- Map.get(neg.timers, {side, option}),
         :wantyes <- get(neg, side, option),
         {:ok, index} <- Map.fetch(neg.owners, option) do
      neg = %{neg | timers: Map.delete(neg.timers, {side, option})}
      neg = put(neg, side, option, :no)
      call(neg, handlers, index, {:timeout, option}, [])
    else
      _ -> {neg, handlers, []}
    end
  end

  @doc "Option states, keyed by option code."
  @spec options(t()) :: %{byte() => %{local: atom(), remote: atom()}}
  def options(neg) do
    (Map.keys(neg.local) ++ Map.keys(neg.remote))
    |> Map.new(fn option ->
      {option, %{local: get(neg, :local, option), remote: get(neg, :remote, option)}}
    end)
  end

  defp owned(neg, handlers, index, side, true, event) do
    {_verb, option} = event

    case get(neg, side, option) do
      :yes ->
        {neg, handlers, []}

      :wantyes ->
        neg = neg |> cancel_timer(side, option) |> put(side, option, :yes)
        call(neg, handlers, index, event, [])

      :wantno ->
        next = if queue(neg, side, option) == :opposite, do: :yes, else: :no
        call(leave_wantno(neg, side, option, next), handlers, index, event, [])

      :no ->
        neg = put(neg, side, option, :requested)
        {neg, handlers, ops} = call(neg, handlers, index, event, [])

        if get(neg, side, option) == :requested do
          neg = put(neg, side, option, :no)
          refusal = {:send, Encoder.command(negative(side), option)}
          {neg, handlers, insert_before_transform(ops, refusal)}
        else
          {neg, handlers, ops}
        end
    end
  end

  defp owned(neg, handlers, index, side, false, event) do
    {_verb, option} = event

    case get(neg, side, option) do
      :no ->
        {neg, handlers, []}

      :wantyes ->
        neg = neg |> cancel_timer(side, option) |> put(side, option, :no)
        call(neg, handlers, index, event, [])

      :wantno ->
        call(leave_wantno(neg, side, option, :no), handlers, index, event, [])

      :yes ->
        neg = put(neg, side, option, :no)
        {neg, handlers, ops} = call(neg, handlers, index, event, [])
        reply = {:send, Encoder.command(negative(side), option)}
        {neg, handlers, place_negative_reply(ops, reply)}
    end
  end

  # The reply leads, unless this call clears the transform: then the clear
  # leads, so the old transform is finished before the reply goes out raw.
  defp place_negative_reply(ops, reply) do
    case Enum.split_with(ops, &match?({:transform, nil}, &1)) do
      {[], _} -> [reply | ops]
      {clears, rest} -> clears ++ [reply | rest]
    end
  end

  defp call(neg, handlers, index, event, ops) do
    {module, state} = Enum.at(handlers, index)

    {state, outs, frames} =
      case module.negotiate(event, state) do
        {:ok, state, outs} -> {state, outs, []}
        {:ok, state, outs, frames} -> {state, outs, frames}
      end

    handlers = List.replace_at(handlers, index, {module, state})
    {neg, out_ops} = emit(neg, outs)
    {neg, transform_ops} = gate(neg, index, module, state)
    {neg, handlers, ops ++ out_ops ++ transform_ops ++ frames_ops(frames)}
  end

  defp frames_ops([]), do: []
  defp frames_ops(frames), do: [{:frames, frames}]

  defp gate(neg, index, module, state) do
    if Code.ensure_loaded?(module) and function_exported?(module, :output_transform, 1) do
      case module.output_transform(state) do
        {transform, _tstate} = active when is_atom(transform) ->
          if neg.transform_owner == index,
            do: {neg, []},
            else: {%{neg | transform_owner: index}, [{:transform, active}]}

        nil when neg.transform_owner == index ->
          {%{neg | transform_owner: nil}, [{:transform, nil}]}

        nil ->
          {neg, []}
      end
    else
      {neg, []}
    end
  end

  defp insert_before_transform(ops, op) do
    {sends, transforms} = Enum.split_with(ops, &match?({:send, _}, &1))
    sends ++ [op | transforms]
  end

  defp emit_one({:subnegotiation, option, payload}, {neg, ops}, _snapshot),
    do: {neg, [{:send, Encoder.command(:subnegotiation, {option, payload})} | ops]}

  defp emit_one({verb, option}, {neg, ops}, snapshot) when verb in [:will, :wont, :do, :dont] do
    side = side_of(verb)
    send = {:send, Encoder.command(verb, option)}
    positive? = verb in [:will, :do]

    case {positive?, get(neg, side, option)} do
      {true, state} when state in [:yes, :wantyes] ->
        {neg, ops}

      {true, :requested} ->
        {put(neg, side, option, :yes), [send | ops]}

      {true, :no} ->
        {neg |> put(side, option, :wantyes) |> arm_timer(side, option), [send | ops]}

      {true, :wantno} ->
        {put_queue(neg, side, option), ops}

      {false, :wantno} ->
        {clear_queue(neg, side, option), ops}

      {false, :no} ->
        {neg, ops}

      # A pre-existing `:yes` waits at `:wantno`. A `:yes` this batch just
      # reached, as in TIMING-MARK, still settles to `:no`.
      {false, :yes} ->
        if snapshot_state(snapshot, side, option) == :yes do
          {enter_wantno(neg, side, option), [send | ops]}
        else
          {neg |> cancel_timer(side, option) |> put(side, option, :no), [send | ops]}
        end

      {false, _state} ->
        {neg |> cancel_timer(side, option) |> put(side, option, :no), [send | ops]}
    end
  end

  defp remember_request(neg, side, option, verb) do
    if get(neg, side, option) == :wantno do
      if verb in [:will, :do],
        do: put_queue(neg, side, option),
        else: clear_queue(neg, side, option)
    else
      neg
    end
  end

  defp enter_wantno(neg, side, option) do
    neg
    |> cancel_timer(side, option)
    |> put(side, option, :wantno)
    |> clear_queue(side, option)
  end

  defp leave_wantno(neg, side, option, next) do
    neg
    |> put(side, option, next)
    |> clear_queue(side, option)
  end

  defp side_of(verb) when verb in [:will, :wont], do: :local
  defp side_of(verb) when verb in [:do, :dont], do: :remote

  defp snapshot_state(snapshot, side, option) do
    snapshot |> Map.fetch!(side) |> Map.get(option, :no)
  end

  defp arm_timer(neg, side, option) do
    token = make_ref()
    message = {:alchemy_negotiation_timeout, side, option, token}
    timer = Process.send_after(self(), message, neg.timeout_ms)
    %{neg | timers: Map.put(neg.timers, {side, option}, {timer, token})}
  end

  defp cancel_timer(neg, side, option) do
    case Map.pop(neg.timers, {side, option}) do
      {nil, _} ->
        neg

      {{timer, _token}, timers} ->
        Process.cancel_timer(timer)
        %{neg | timers: timers}
    end
  end

  defp negative(:local), do: :wont
  defp negative(:remote), do: :dont

  defp queue(neg, side, option), do: Map.get(neg.queues, {side, option}, :empty)

  defp put_queue(neg, side, option) do
    %{neg | queues: Map.put(neg.queues, {side, option}, :opposite)}
  end

  defp clear_queue(neg, side, option) do
    %{neg | queues: Map.delete(neg.queues, {side, option})}
  end

  defp get(neg, side, option), do: neg |> Map.fetch!(side) |> Map.get(option, :no)

  defp put(neg, side, option, state),
    do: Map.put(neg, side, Map.put(Map.fetch!(neg, side), option, state))
end
