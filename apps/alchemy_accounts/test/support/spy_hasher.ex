defmodule AlchemyAccounts.SpyHasher do
  @moduledoc false

  def hash(password) do
    send(self(), {:hasher_called, :hash})
    apply(hasher(), :hash, [password])
  end

  def verify(password, hash) do
    send(self(), {:hasher_called, :verify})
    apply(hasher(), :verify, [password, hash])
  end

  def no_user_verify do
    send(self(), {:hasher_called, :no_user_verify})
    apply(hasher(), :no_user_verify, [])
  end

  defp hasher, do: Module.concat([AlchemyAccounts, Hasher, Argon2])
end
