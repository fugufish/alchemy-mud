defmodule AlchemyEcho do
  @moduledoc """
  Telnet ECHO (option 1) for one connection.

  This is an opt-in T2 protocol plugin (id/key `:echo`) that owns option 1.
  Add `:alchemy_echo` to `config :alchemy_runtime, :plugins` and `:echo` to
  `connection: [protocol_handlers: [..., :echo]]` to load it.

  For a password or login prompt, a session returns `suppress/0` ahead of the
  prompt in its messages, such as `[AlchemyEcho.suppress(), {:prompt,
  "Password: "}]`, to stop client local echo, and returns `restore/0` with
  its next messages once the secret line is read, such as
  `[AlchemyEcho.restore(), {:text, "Welcome.\\r\\n"}]`, to resume it. Session
  callbacks run inside the connection, so they must use these message forms.
  Code outside the connection calls `suppress/1` and `restore/1` with the
  connection pid instead; called from inside the connection they return
  `{:error, :in_connection}`. Each affects only its own connection. This
  plugin does not echo characters itself.

  `suppress/0,1` requests `IAC WILL ECHO` and `restore/0,1` requests
  `IAC WONT ECHO`. The message forms are queued in order with the messages
  around them. `suppress/1` and `restore/1` return the
  `AlchemyCore.Connection.request_option/3` result unchanged: `:ok` means the
  owning handler was called and its output was applied (it does not mean the
  peer agreed), or `{:error, :invalid_request | :unowned_option | :slow_client
  | :closed | :in_connection}`.

  After a restore the local side stays pending at `:wantno` until the client
  confirms with `DONT ECHO`; a re-suppress requested while pending is queued
  until that confirmation. ECHO state is per connection and vanishes on close;
  if a connection closes mid-password, no input is logged by this plugin.
  """

  alias AlchemyCore.Connection

  @type error :: :invalid_request | :unowned_option | :slow_client | :closed | :in_connection

  @doc """
  Session message that asks the client to stop local echo.

  Return it from a session callback ahead of the prompt it protects.
  """
  @spec suppress() :: {:request_option, :will, 1}
  def suppress, do: {:request_option, :will, 1}

  @doc """
  Session message that asks the client to resume local echo.
  """
  @spec restore() :: {:request_option, :wont, 1}
  def restore, do: {:request_option, :wont, 1}

  @doc """
  Asks connection `conn`'s client to stop local echo, from outside `conn`.

  Sends `IAC WILL ECHO` when option 1 is off. A repeat while that request
  is outstanding or already agreed sends nothing.
  """
  @spec suppress(GenServer.server()) :: :ok | {:error, error()}
  def suppress(conn), do: Connection.request_option(conn, :will, 1)

  @doc """
  Asks connection `conn`'s client to resume local echo, from outside `conn`.

  Sends `IAC WONT ECHO` when option 1 is on. A repeat while that disable
  is outstanding or echo is already off sends nothing.
  """
  @spec restore(GenServer.server()) :: :ok | {:error, error()}
  def restore(conn), do: Connection.request_option(conn, :wont, 1)
end
