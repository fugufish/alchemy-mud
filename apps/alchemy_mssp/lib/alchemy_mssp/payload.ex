defmodule AlchemyMssp.Payload do
  @moduledoc """
  Builds an MSSP subnegotiation body. Core adds the framing and escapes IAC bytes.
  """

  @spec build([{String.t(), String.t() | integer() | [String.t() | integer()]}]) ::
          {binary(), [String.t()]}
  def build(variables) do
    {parts, dropped} =
      Enum.reduce(variables, {[], []}, fn {name, value}, {parts, dropped} ->
        with true <- valid_name?(name),
             {:ok, values} <- encode_values(value) do
          group = [<<1>>, name, Enum.map(values, &[<<2>>, &1])]
          {[group | parts], dropped}
        else
          _ -> {parts, [name | dropped]}
        end
      end)

    {parts |> Enum.reverse() |> IO.iodata_to_binary(), Enum.reverse(dropped)}
  end

  defp valid_name?(name), do: is_binary(name) and name != "" and safe?(name)

  defp encode_values(values) when is_list(values) and values != [] do
    Enum.reduce_while(values, {:ok, []}, fn value, {:ok, encoded} ->
      case encode_value(value) do
        {:ok, value} -> {:cont, {:ok, [value | encoded]}}
        :error -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, encoded} -> {:ok, Enum.reverse(encoded)}
      :error -> :error
    end
  end

  defp encode_values(value) do
    case encode_value(value) do
      {:ok, encoded} -> {:ok, [encoded]}
      :error -> :error
    end
  end

  defp encode_value(value) when is_integer(value), do: {:ok, Integer.to_string(value)}

  defp encode_value(value) when is_binary(value) do
    if safe?(value), do: {:ok, value}, else: :error
  end

  defp encode_value(_), do: :error

  defp safe?(value), do: :binary.match(value, [<<0>>, <<1>>, <<2>>]) == :nomatch
end
