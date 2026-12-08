defmodule AlchemyMlsp do
  @moduledoc """
  Public API for Mud Server Link Protocol (MSLP) output.

  MSLP links are ordinary connection text and need no capability check before
  sending. `supported?/1` reads the `{:mtts, result}` session frame (or its
  bare result map), where `result.flags.mslp` reports client support.

  Do not call `send/2` from `Alchemy.Session.handle_frame/2`: that callback
  runs in the connection process, so calling `Connection.push/2` there would
  deadlock. Return the text term from `outbound/1` in the callback's message
  list instead.
  """

  alias AlchemyCore.Connection
  alias AlchemyMlsp.Link

  @type link ::
          {:link, binary()}
          | {:send, binary(), binary()}
          | {:prompt, binary(), binary()}
          | {:menu, binary(), [{binary(), binary()}, ...]}

  @doc "Returns the MSLP bytes for a link, or `{:error, :invalid}`."
  @spec encode(term()) :: {:ok, binary()} | {:error, :invalid}
  def encode(link), do: Link.encode(link)

  @doc "Returns a connection text term for a session's outbound message list."
  @spec outbound(term()) :: {:ok, {:text, binary()}} | {:error, :invalid}
  def outbound(link) do
    with {:ok, bytes} <- encode(link), do: {:ok, {:text, bytes}}
  end

  @doc """
  Queues a link through `AlchemyCore.Connection.push/2`.

  Invalid links are rejected before anything is queued. The connection may
  also return `{:error, :slow_client}` or `{:error, :closed}`.
  """
  @spec send(GenServer.server(), term()) ::
          :ok | {:error, :invalid | :slow_client | :closed}
  def send(conn, link) do
    with {:ok, term} <- outbound(link), do: Connection.push(conn, term)
  end

  @doc """
  Reports whether an MTTS frame or result map has the boolean `:mslp` flag.

  Returns `false` for every other term, including incomplete MTTS results.
  """
  @spec supported?(term()) :: boolean()
  def supported?({:mtts, %{flags: %{mslp: true}}}), do: true
  def supported?(%{flags: %{mslp: true}}), do: true
  def supported?(_), do: false
end
