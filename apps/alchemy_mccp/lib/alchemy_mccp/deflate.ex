defmodule AlchemyMccp.Deflate do
  @moduledoc """
  Outbound zlib transform for one MCCP2 activation.

  The state is `%{z: z}`, where `z` is a `:zlib` deflate stream opened with
  `:zlib.deflateInit/1` on the connection process. Each non-empty write is
  sync-flushed so the client can inflate it immediately. `finish/1` writes the
  stream trailer and closes the stream; the terminal state `%{z: nil}` makes a
  repeated `finish/1` a no-op.
  """

  @behaviour Alchemy.Protocol.Transform

  @impl true
  def transform(iodata, %{z: z} = state) when is_reference(z) do
    if IO.iodata_length(iodata) == 0 do
      {[], state}
    else
      {:zlib.deflate(z, iodata, :sync), state}
    end
  end

  @impl true
  def finish(%{z: nil} = state), do: {[], state}

  def finish(%{z: z}) do
    trailer = :zlib.deflate(z, [], :finish)
    :ok = :zlib.deflateEnd(z)
    :ok = :zlib.close(z)
    {trailer, %{z: nil}}
  end
end
