defmodule AlchemyAccounts.Hasher do
  @moduledoc """
  Password hashing seam used by `AlchemyAccounts.Auth`.

  `AlchemyAccounts.Hasher.Argon2` is the default implementation. Callers can
  pass another module through the `:hasher` option of each `Auth` function.
  """

  @doc "Hashes a plaintext password into a self-describing hash string."
  @callback hash(password :: binary()) :: String.t()

  @doc "Checks a plaintext password against a stored hash."
  @callback verify(password :: binary(), hash :: String.t()) :: boolean()

  @doc "Spends the cost of one hash when no account exists, then returns `false`."
  @callback no_user_verify() :: false
end
