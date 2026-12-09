defmodule Alchemy.Protocol.Handler do
  @moduledoc """
  Contract for a registered protocol handler.

  ## `negotiate/2`

  `negotiate/2` receives inbound option verbs and `{:timeout, option}`.
  `AlchemyCore.Connection.request_option/3` also delivers
  `{:request, verb, option}` to the first handler that owns that option.
  Handlers are not sent a request unless a caller asks. A handler with no
  clause for that event crashes only its own connection.

    * `{:ok, state, outs}` - emits `outs` as negotiation output.
    * `{:ok, state, outs, frames}` - emits `outs`, then delivers `frames` to
      the session in the same connection turn.

  ## `decode/2`

  Handlers are tried in order for each non-verb event.

    * `{:frames, frames, state}` - claims the event: later handlers are not
      called and `frames` go to the session.
    * `{:pass, state}` - leaves the event to the next handler.
    * `{:pass, frames, outs, state}` - never claims the event. `frames` are
      delivered ahead of whatever the event finally yields, and `outs` are
      emitted as negotiation output before any frame reaches the session and
      before the next event is processed. `outs` do not consult
      `output_transform/1`.
    * `{:frames, frames, outs, state}` - claims the event like the three-tuple
      form and emits `outs` in the same order as the pass form.

  When every handler passes, a line event yields `{:line, line}` and any
  other event yields no frame.

  ## `flush/1` (optional)

  Called only when the connection stops on its idle timeout, before the
  transport closes. The returned frames are delivered to the session. Client
  closes, slow-client and transport-error stops do not call it, nor does an
  idle timeout after the session has already asked to stop.
  """

  @type option_event ::
          {:will | :wont | :do | :dont | :timeout, byte()}
          | {:request, :will | :wont | :do | :dont, byte()}
  @type negotiation_out ::
          {:will | :wont | :do | :dont, byte()} | {:subnegotiation, byte(), iodata()}

  @callback options() :: [0..255]
  @callback init(term()) :: {:ok, term(), [negotiation_out()]}
  @callback negotiate(option_event(), term()) ::
              {:ok, term(), [negotiation_out()]}
              | {:ok, term(), [negotiation_out()], [term()]}
  @callback decode(
              {:line, binary()} | {:subnegotiation, byte(), binary()} | {:command, byte()},
              term()
            ) ::
              {:frames, [term()], term()}
              | {:frames, [term()], [negotiation_out()], term()}
              | {:pass, term()}
              | {:pass, [term()], [negotiation_out()], term()}
  @callback encode(term(), term()) :: {:ok, iodata(), term()} | :pass
  @callback output_transform(term()) :: nil | {module(), term()}
  @callback flush(term()) :: [term()]
  @optional_callbacks output_transform: 1, flush: 1
end
