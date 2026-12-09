defmodule AlchemyAccounts.AccountFixtures do
  @moduledoc false

  @alphabet ~c"abcdefghijklmnopqrstuvwxyz0123456789"

  def unique_name do
    suffix =
      for _ <- 1..8, into: "" do
        <<Enum.random(@alphabet)>>
      end

    "t" <> suffix
  end

  def bytes_password(size) when is_integer(size) and size >= 0 do
    String.duplicate("a", size)
  end

  def multibyte_password(7), do: String.duplicate("é", 3) <> "a"
  def multibyte_password(8), do: String.duplicate("é", 4)
  def multibyte_password(128), do: String.duplicate("é", 64)
  def multibyte_password(129), do: String.duplicate("é", 64) <> "a"
end
