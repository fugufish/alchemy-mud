defmodule Alchemy.Protocol.Transform do
  @moduledoc """
  Contract for a negotiated outbound byte-stream transform.

  `finish/1` is optional. When the connection removes or replaces an installed
  transform it calls `finish/1` once with the last state and writes the
  returned trailer untransformed, ahead of any later bytes. On a teardown that
  cannot deliver it, the trailer is dropped.
  """
  @callback transform(iodata(), term()) :: {iodata(), term()}
  @callback finish(term()) :: {iodata(), term()}
  @optional_callbacks finish: 1
end
