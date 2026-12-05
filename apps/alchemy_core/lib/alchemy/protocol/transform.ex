defmodule Alchemy.Protocol.Transform do
  @moduledoc "Contract for a negotiated outbound byte-stream transform."
  @callback transform(iodata(), term()) :: {iodata(), term()}
end
