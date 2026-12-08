defmodule AlchemyMtts.Handler do
  @moduledoc """
  Negotiates Telnet option 24 (TTYPE, RFC 1091) and runs one MTTS cycle.

  `init/1` offers `DO 24` through `AlchemyTelnet.QMethod`. The first `SEND`
  goes out only when `negotiate/2` moves the remote side from `:wantyes` to
  `:yes`. Later `SEND`s leave `decode/2` as negotiation output, ahead of the
  next parser event. A connection runs one cycle. After that cycle has closed,
  a `WILL 24` that finds the remote side `:no` is accepted with another
  `DO 24` and does not open a new cycle or send `SEND`.

  An `IS` that arrives while no cycle is waiting (`:probing` or `:reported`)
  is ignored. So is any option-24 subnegotiation whose body is not
  `IS` followed by a payload. `SB 24 IS SE` captures the empty binary `""`.

  ## Options

    * `:quiet_ms` — positive integer, default `5_000`. Each `SEND` stores a
      deadline this far ahead. The next `decode/2` event after that deadline
      closes the cycle with `:quiet` and is not claimed or changed.
    * `:notify` — a pid, or `nil`. When set, the handler sends:

      * `{:alchemy_mtts, :negotiated, event, q_state}` after each
        `negotiate/2`. `q_state` is `AlchemyTelnet.QMethod.state/3` for the
        remote side of option 24.
      * `{:alchemy_mtts, :captured, raw}` after each appended `IS`.
      * `{:alchemy_mtts, :closed, reason, result}` when the cycle closes.
        `reason` is `:repeat`, `:bound`, `:refused`, `:timeout`, `:quiet`
        or `:idle`.

  ## Frame

  The cycle produces one `{:mtts, result}` frame, in the callback that closes
  it, and never before. `result` is a map:

      %{client_name, terminal_type, flags, bitvector, raw}

  `raw` holds the distinct `IS` payloads in order, with no UTF-8 check.
  `client_name` and `terminal_type` are the first and second entries, or
  `nil` when that entry is missing. `flags` and `bitvector` come from
  `AlchemyMtts.Flags.parse/1` on the third entry. When that entry is missing
  or does not parse, `flags` is `%{}` and `bitvector` is `nil`.

  ## Close paths

    * `:repeat` or `:bound` — `decode/2` returns
      `{:pass, [{:mtts, result}], [], state}` for an `IS`.
    * `:refused` — `negotiate/2` returns
      `{:ok, state, outs, [{:mtts, result}]}` for `WONT 24`.
    * `:timeout` — `negotiate/2` returns the same shape for `{:timeout, 24}`
      while the offer is still unanswered.
    * `:quiet` — `decode/2` returns
      `{:pass, [{:mtts, result}], [], state}` on the next event after the
      quiet deadline. That event stays available to later handlers.
    * `:idle` — `flush/1` returns `[{:mtts, result}]` when the connection's
      idle timeout fires during `:probing` or `:awaiting`.

  `flush/1` returns `[]` once the cycle has already closed. A client close,
  a slow client or a transport error does not call `flush/1`, so those stops
  report no frame.

  When a `decode/2` event carries neither a frame nor a `SEND`, the handler
  returns `{:pass, state}`. `encode/2` always returns `:pass`.

  ## Bound

  `max_sends/0` is 4 and is not configurable. The `WILL` that opens the cycle
  counts as the first `SEND`. A compliant client then sends three distinct
  values — client name, terminal type and `MTTS <n>` — and repeats the last
  one. Four is the smallest bound that lets that exchange finish on the
  repeat. A client that never repeats stops after the `IS` that answers the
  fourth `SEND`, with `:bound`. A plain RFC 1091 client that repeats its
  single terminal type stops at the second `SEND`.
  """

  @behaviour Alchemy.Protocol.Handler

  alias AlchemyMtts.Flags
  alias AlchemyTelnet.QMethod

  @option 24
  @max_sends 4
  @default_quiet_ms 5_000

  defstruct q: nil,
            phase: :probing,
            raw: [],
            sends: 0,
            deadline: nil,
            quiet_ms: @default_quiet_ms,
            notify: nil

  @doc "Most `SEND`s one connection emits. Not configurable."
  @spec max_sends() :: 4
  def max_sends, do: @max_sends

  @impl true
  def options, do: [@option]

  @impl true
  def init(opts) when is_list(opts) do
    {q, outs} = QMethod.request(QMethod.new(), :him, @option, :enable)

    state = %__MODULE__{
      q: q,
      quiet_ms: quiet_ms(opts),
      notify: notify_pid(opts)
    }

    {:ok, state, outs}
  end

  @impl true
  def negotiate(event, %__MODULE__{} = state) do
    {state, outs, frames} = apply_negotiation(event, state)
    notify(state, {:alchemy_mtts, :negotiated, event, QMethod.state(state.q, :him, @option)})

    case frames do
      [] -> {:ok, state, outs}
      frames -> {:ok, state, outs, frames}
    end
  end

  @impl true
  def decode(event, %__MODULE__{} = state) do
    if quiet_elapsed?(state) do
      pass_close(state, :quiet)
    else
      decode_event(event, state)
    end
  end

  @impl true
  def encode(_message, %__MODULE__{}), do: :pass

  @impl true
  def flush(%{phase: phase} = state) when phase in [:probing, :awaiting] do
    {_state, result} = report(state, :idle)
    [{:mtts, result}]
  end

  def flush(%__MODULE__{}), do: []

  # A WILL while :no is the late reply after a timeout or a WONT. QMethod
  # re-sends DO. That reply carries no SEND, and the cycle stays closed.
  defp apply_negotiation({:will, @option} = event, state) do
    before = QMethod.state(state.q, :him, @option)
    {q, outs} = QMethod.inbound(state.q, event, true)
    {state, extra} = open_cycle(%{state | q: q}, before)
    {state, outs ++ extra, []}
  end

  defp apply_negotiation({:wont, @option} = event, state) do
    {q, outs} = QMethod.inbound(state.q, event, true)
    state = %{state | q: q}

    if state.phase in [:probing, :awaiting] do
      close(state, :refused, outs)
    else
      {state, outs, []}
    end
  end

  defp apply_negotiation({:timeout, @option}, state) do
    {q, outs} = QMethod.timeout(state.q, :him, @option)
    state = %{state | q: q}

    if state.phase == :probing do
      close(state, :timeout, outs)
    else
      {state, outs, []}
    end
  end

  defp apply_negotiation({verb, @option} = event, state) when verb in [:do, :dont] do
    {q, outs} = QMethod.inbound(state.q, event, false)
    {%{state | q: q}, outs, []}
  end

  defp apply_negotiation(_event, state), do: {state, [], []}

  defp open_cycle(%{phase: :probing} = state, {before, _}) when before not in [:yes, :no] do
    case QMethod.state(state.q, :him, @option) do
      {:yes, _} ->
        state = %{state | phase: :awaiting, sends: 1, deadline: deadline(state)}
        {state, [send_request()]}

      _other ->
        {state, []}
    end
  end

  defp open_cycle(state, _before), do: {state, []}

  defp decode_event(
         {:subnegotiation, @option, <<0, payload::binary>>},
         %{phase: :awaiting} = state
       ) do
    capture(state, payload)
  end

  defp decode_event(_event, state), do: {:pass, state}

  defp capture(state, payload) do
    if repeat?(state.raw, payload) do
      pass_close(state, :repeat)
    else
      state = append(state, payload)

      if state.sends == @max_sends do
        pass_close(state, :bound)
      else
        state = %{state | sends: state.sends + 1, deadline: deadline(state)}
        {:pass, [], [send_request()], state}
      end
    end
  end

  defp append(state, payload) do
    raw = state.raw ++ [payload]
    state = %{state | raw: raw}
    notify(state, {:alchemy_mtts, :captured, raw})
    state
  end

  defp repeat?([_ | _] = raw, payload), do: payload == List.last(raw)
  defp repeat?(_raw, _payload), do: false

  defp pass_close(state, reason) do
    {state, result} = report(state, reason)
    {:pass, [{:mtts, result}], [], state}
  end

  defp close(state, reason, outs) do
    {state, result} = report(state, reason)
    {state, outs, [{:mtts, result}]}
  end

  defp report(state, reason) do
    result = result(state)
    state = %{state | phase: :reported}
    notify(state, {:alchemy_mtts, :closed, reason, result})
    {state, result}
  end

  defp result(%{raw: raw}) do
    {flags, bitvector} =
      case Flags.parse(Enum.at(raw, 2)) do
        {:ok, %{flags: flags, bitvector: bitvector}} -> {flags, bitvector}
        :error -> {%{}, nil}
      end

    %{
      client_name: Enum.at(raw, 0),
      terminal_type: Enum.at(raw, 1),
      flags: flags,
      bitvector: bitvector,
      raw: raw
    }
  end

  defp quiet_elapsed?(%{phase: :awaiting, deadline: deadline}) when is_integer(deadline) do
    System.monotonic_time(:millisecond) >= deadline
  end

  defp quiet_elapsed?(_state), do: false

  defp deadline(%{quiet_ms: quiet_ms}), do: System.monotonic_time(:millisecond) + quiet_ms

  defp send_request, do: {:subnegotiation, @option, <<1>>}

  defp notify(%{notify: pid}, message) when is_pid(pid), do: send(pid, message)
  defp notify(_state, _message), do: :ok

  defp quiet_ms(opts) do
    case Keyword.get(opts, :quiet_ms, @default_quiet_ms) do
      ms when is_integer(ms) and ms > 0 ->
        ms

      other ->
        raise ArgumentError, ":quiet_ms must be a positive integer, got: #{inspect(other)}"
    end
  end

  defp notify_pid(opts) do
    case Keyword.get(opts, :notify) do
      nil ->
        nil

      pid when is_pid(pid) ->
        pid

      other ->
        raise ArgumentError, ":notify must be a pid or nil, got: #{inspect(other)}"
    end
  end
end
