defmodule Alchemy.Protocol.Handler do
  @moduledoc "Contract for a registered protocol handler."

  @type option_event :: {:will | :wont | :do | :dont | :timeout, byte()}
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
