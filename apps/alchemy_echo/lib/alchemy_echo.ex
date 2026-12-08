defmodule AlchemyEcho do
  @moduledoc """
  Telnet ECHO (option 1) for one connection.

  This is an opt-in T2 protocol plugin (id/key `:echo`) that owns option 1.
  Add `:alchemy_echo` to `config :alchemy_runtime, :plugins` and `:echo` to
  `connection: [protocol_handlers: [..., :echo]]` to load it.

  For a password or login prompt, call `suppress/1` before sending the prompt
  to stop client local echo, then call `restore/1` after the secret is read to
  resume it. Both take one connection pid and affect only that connection.
  This plugin does not echo characters itself.

  `suppress/1` requests `IAC WILL ECHO` and `restore/1` requests
  `IAC WONT ECHO`. Both return the `AlchemyCore.Connection.request_option/3`
  result unchanged: `:ok` means the owning handler was called and its output
  was applied (it does not mean the peer agreed), or
  `{:error, :invalid_request | :unowned_option | :slow_client | :closed}`.

  After `restore/1` the local side stays pending at `:wantno` until the client
  confirms with `DONT ECHO`; a re-suppress requested while pending is queued
  until that confirmation. ECHO state is per connection and vanishes on close;
  if a connection closes mid-password, no input is logged by this plugin.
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
