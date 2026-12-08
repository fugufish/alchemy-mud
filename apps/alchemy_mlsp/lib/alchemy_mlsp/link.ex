defmodule AlchemyMlsp.Link do
  @moduledoc ~S"""
  Encodes links for the [Mud Server Link Protocol](https://mudhalla.net/tintin/protocols/mslp/).

  `T` is display text, `C` is a command, and `ESC` and `BEL` are `\e` and `\a`:

  | Link | Bytes |
  | --- | --- |
  | `{:link, T}` | `\e[4m` T `\e[24m` |
  | `{:send, T, C}` | `\e]68;1;SEND;` C `\a\e[4m` T `\e[24m` |
  | `{:prompt, T, C}` | `\e]68;1;PROMPT;` C `\a\e[4m` T `\e[24m` |
  | `{:menu, T, [{name, command}, ...]}` | `\e]68;1;MENU;{name}{command}...\a\e[4m` T `\e[24m` |

  Every field must be a non-empty binary without NUL, BEL, ESC, CR or LF.
  Menu names and commands also cannot contain braces. ESC could terminate the
  underline or start another escape sequence; the connection's text encoder
  rewrites CR and LF, which would change these exact bytes on the wire.
  """

  @forbidden [<<0>>, <<7>>, <<27>>, <<13>>, <<10>>]
  @menu_forbidden @forbidden ++ ["{", "}"]

  @doc """
  Returns the encoded MSLP bytes, or `{:error, :invalid}` for an invalid link.
  """
  @spec encode(term()) :: {:ok, binary()} | {:error, :invalid}
  def encode({:link, text}) do
    if valid_field?(text) do
      {:ok, underline(text)}
    else
      {:error, :invalid}
    end
  end

  def encode({label, text, command}) when label in [:send, :prompt] do
    if valid_field?(text) and valid_field?(command) do
      label_bytes = if label == :send, do: "SEND", else: "PROMPT"
      {:ok, "\e]68;1;" <> label_bytes <> ";" <> command <> "\a" <> underline(text)}
    else
      {:error, :invalid}
    end
  end

  def encode({:menu, text, [_ | _] = pairs}) do
    if valid_field?(text) and valid_pairs?(pairs) do
      body =
        Enum.map_join(pairs, "", fn {name, command} -> "{" <> name <> "}{" <> command <> "}" end)

      {:ok, "\e]68;1;MENU;" <> body <> "\a" <> underline(text)}
    else
      {:error, :invalid}
    end
  end

  def encode(_), do: {:error, :invalid}

  defp underline(text), do: "\e[4m" <> text <> "\e[24m"

  defp valid_field?(value, forbidden \\ @forbidden) do
    is_binary(value) and byte_size(value) > 0 and :binary.match(value, forbidden) == :nomatch
  end

  defp valid_pairs?([]), do: true

  defp valid_pairs?([{name, command} | rest]) do
    valid_field?(name, @menu_forbidden) and
      valid_field?(command, @menu_forbidden) and
      valid_pairs?(rest)
  end

  defp valid_pairs?(_), do: false
end
