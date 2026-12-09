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

  @doc """
  Matches `expr` against `pattern` and returns the value. On failure it
  reports only `message`, never the value, which may hold a password.
  Bind results at the call site: `{:ok, account} = assert_safe({:ok, _}, expr)`.
  """
  defmacro assert_safe(pattern, expr, message \\ "unexpected result (value hidden)") do
    quote do
      case unquote(expr) do
        unquote(pattern) = result -> result
        _ -> ExUnit.Assertions.flunk(unquote(message))
      end
    end
  end

  @doc """
  Fails with `message` unless `condition` is `true`. Unlike `assert`, it never
  renders operands or call arguments, which may hold a password.
  """
  def check!(true, _message), do: :ok
  def check!(_condition, message), do: ExUnit.Assertions.flunk(message)

  @doc """
  Calls `fun`. If it raises or throws, fails with the exception module only,
  so neither the message nor stacktrace arguments (which may hold a password)
  are printed.
  """
  def call_safely(label, fun) do
    fun.()
  rescue
    exception in ExUnit.AssertionError ->
      reraise exception, __STACKTRACE__

    exception ->
      ExUnit.Assertions.flunk("#{label} raised #{inspect(exception.__struct__)}")
  catch
    kind, _ ->
      ExUnit.Assertions.flunk("#{label} #{kind}")
  end
end
