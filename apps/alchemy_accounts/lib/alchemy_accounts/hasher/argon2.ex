defmodule AlchemyAccounts.Hasher.Argon2 do
  @moduledoc """
  Argon2id hasher with fixed parameters.

  `m_cost` is a log2 exponent in `argon2_elixir`, so 15 means 32768 KiB. The
  parameters are always passed explicitly, so application env for
  `:argon2_elixir` cannot weaken them. Verification reads the parameters back
  from the stored PHC string.
  """

  @behaviour AlchemyAccounts.Hasher

  @opts [t_cost: 2, m_cost: 15, parallelism: 1, argon2_type: 2]

  @impl true
  def hash(password) when is_binary(password), do: Argon2.hash_pwd_salt(password, @opts)

  @impl true
  def verify(password, hash) when is_binary(password) and is_binary(hash),
    do: Argon2.verify_pass(password, hash)

  @impl true
  def no_user_verify, do: Argon2.no_user_verify(@opts)
end
