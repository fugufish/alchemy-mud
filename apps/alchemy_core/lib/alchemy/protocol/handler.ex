defmodule Alchemy.Protocol.Handler do
  @moduledoc """
  Contract for a registered protocol handler.

  `negotiate/2` receives inbound option verbs and `{:timeout, option}`.
  `AlchemyCore.Connection.request_option/3` also delivers
  `{:request, verb, option}` to the first handler that owns that option.
  Handlers are not sent a request unless a caller asks. A handler with no
  clause for that event crashes only its own connection.
  """

  @type option_event ::
          {:will | :wont | :do | :dont | :timeout, byte()}
          | {:request, :will | :wont | :do | :dont, byte()}
  @type negotiation_out ::
          {:will | :wont | :do | :dont, byte()} | {:subnegotiation, byte(), iodata()}

  @callback options() :: [0..255]
  @callback init(term()) :: {:ok, term(), [negotiation_out()]}
  @callback negotiate(option_event(), term()) :: {:ok, term(), [negotiation_out()]}
  @callback decode(
              {:line, binary()} | {:subnegotiation, byte(), binary()} | {:command, byte()},
              term()
            ) :: {:frames, [term()], term()} | {:pass, term()}
  @callback encode(term(), term()) :: {:ok, iodata(), term()} | :pass
  @callback output_transform(term()) :: nil | {module(), term()}
  @optional_callbacks output_transform: 1
end
