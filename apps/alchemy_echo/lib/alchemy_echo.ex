defmodule AlchemyEcho do
  @moduledoc """
  Telnet ECHO (option 1) for one connection.

  `suppress/1` asks the client to stop local echo. `restore/1` asks the
  client to resume it. This plugin does not echo characters itself. Both
  calls return the `AlchemyCore.Connection.request_option/3` result unchanged.
  """

  alias AlchemyCore.Connection

  @doc """
  Asks this connection's client to stop local echo.

  Sends `IAC WILL ECHO` when option 1 is off. A repeat while that request
  is outstanding or already agreed sends nothing.
  """
  @spec suppress(GenServer.server()) ::
          :ok | {:error, :invalid_request | :unowned_option | :slow_client | :closed}
  def suppress(conn), do: Connection.request_option(conn, :will, 1)

  @doc """
  Asks this connection's client to resume local echo.

  Sends `IAC WONT ECHO` when option 1 is on. A repeat while that disable
  is outstanding or echo is already off sends nothing.
  """
  @spec restore(GenServer.server()) ::
          :ok | {:error, :invalid_request | :unowned_option | :slow_client | :closed}
  def restore(conn), do: Connection.request_option(conn, :wont, 1)
end
