defmodule AlchemyGmcp do
  @moduledoc """
  Server-to-client GMCP send API.

  `outbound/2` builds the term `encode/2` accepts. `send/3` queues that
  term through `AlchemyCore.Connection.push/2`. Both default `data` to
  `:absent`. See `AlchemyGmcp.Handler` for the option-201 rules and for
  why a session must not call `send/3` from `handle_frame/2`.
  """

  alias AlchemyCore.Connection

  @doc """
  Builds `{:alchemy_gmcp, :send, body}` for the handler's `encode/2`.

  `data` defaults to `:absent`, so `outbound/1` sends the message name
  with no JSON. Any other term is encoded with `JSON.encode!/1`, and
  `nil` is JSON `null`. An invalid name, or a term `JSON.encode!/1`
  cannot encode, returns `{:error, :invalid}`.
  """
  @spec outbound(message :: binary(), data :: :absent | term()) ::
          {:ok, {:alchemy_gmcp, :send, binary()}} | {:error, :invalid}
  def outbound(message, data \\ :absent)

  def outbound(message, data) do
    case AlchemyGmcp.Outbound.build(message, data) do
      {:ok, body} -> {:ok, {:alchemy_gmcp, :send, body}}
      {:error, :invalid} = error -> error
    end
  end

  @doc """
  Queues one GMCP message on `conn`.

  Returns `:ok` when the term was handed to the connection, including
  when option 201 is off and `encode/2` writes no bytes. Returns
  `{:error, :invalid}` when `outbound/2` rejects the arguments, and
  `{:error, :slow_client | :closed}` from `AlchemyCore.Connection.push/2`.

  Do not call this from `Alchemy.Session.handle_frame/2`. That callback
  runs in the connection process, and `push/2` calls the same process,
  so the call deadlocks. Return the term from `outbound/1` or
  `outbound/2` in the callback's message list instead.
  """
  @spec send(GenServer.server(), message :: binary(), data :: :absent | term()) ::
          :ok | {:error, :invalid | :slow_client | :closed}
  def send(conn, message, data \\ :absent)

  def send(conn, message, data) do
    with {:ok, term} <- outbound(message, data), do: Connection.push(conn, term)
  end
end
