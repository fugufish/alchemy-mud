defmodule AlchemyGmcp.Outbound do
  @moduledoc """
  Builds the body of a server-to-client GMCP subnegotiation.

  `build/2` accepts the same names as `AlchemyGmcp.Message.valid_outbound_name?/1`.
  `:absent` sends the name alone. Any other term is encoded with
  `JSON.encode!/1` and appended after one space. `nil` becomes JSON `null`.

  A term `JSON.encode!/1` cannot encode, or JSON text that is not valid
  UTF-8, returns `{:error, :invalid}`. `build/2` does not raise. Doubling
  `0xFF` for Telnet is left to the handler's `encode/2`.
  """

  alias AlchemyGmcp.Message

  @doc """
  Returns `{:ok, body}` or `{:error, :invalid}`.

  `data` defaults to `:absent`, so `build/1` sends a message with no JSON.
  """
  @spec build(binary(), :absent | term()) :: {:ok, binary()} | {:error, :invalid}
  def build(message, data \\ :absent)

  def build(message, data) when is_binary(message) do
    if Message.valid_outbound_name?(message) do
      encode(message, data)
    else
      {:error, :invalid}
    end
  end

  def build(_message, _data), do: {:error, :invalid}

  defp encode(message, :absent), do: {:ok, message}

  # JSON.encode!/1 raises ErlangError for a non-UTF-8 byte, Protocol.UndefinedError
  # when no encoder exists, ArgumentError for a bad map key, UnicodeConversionError
  # for a charlist key outside Unicode, and FunctionClauseError for an improper list.
  # Elixir 1.20 has no JSON.EncodeError; rescuing that name is a compile warning.
  defp encode(message, data) do
    json = JSON.encode!(data)

    if is_binary(json) and String.valid?(json) do
      {:ok, message <> " " <> json}
    else
      {:error, :invalid}
    end
  rescue
    ErlangError -> {:error, :invalid}
    Protocol.UndefinedError -> {:error, :invalid}
    ArgumentError -> {:error, :invalid}
    UnicodeConversionError -> {:error, :invalid}
    FunctionClauseError -> {:error, :invalid}
  end
end
