defmodule AlchemyAccounts do
  @moduledoc """
  Account credentials: registration, authentication and name availability.

  The plugin stores accounts in `Alchemy.Repo` and starts no processes. It
  takes plain values and an optional peer address, never sockets, and
  depends on no web, telnet or runtime application. Core loads it only
  when `:alchemy_accounts` is in `:alchemy_runtime, :plugins`.
  """
end
