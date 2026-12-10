defmodule Alchemy.JsonSafe do
  @moduledoc """
  Deterministic conversion of Elixir terms to JSON-safe values.

  Atoms other than `nil`, `true`, and `false` become strings; tuples become
  lists; structs become maps without `__struct__`; map keys become strings;
  and non-UTF-8 binaries become lowercase hex. Other terms are inspected.
  """

  @spec encode(term()) :: term()
  def encode(term) when term in [nil, true, false], do: term
  def encode(term) when is_atom(term), do: Atom.to_string(term)
  def encode(term) when is_number(term), do: term

  def encode(term) when is_binary(term) do
    if String.valid?(term), do: term, else: Base.encode16(term, case: :lower)
  end

  def encode(term) when is_tuple(term), do: term |> Tuple.to_list() |> encode()
  def encode(term) when is_list(term), do: Enum.map(term, &encode/1)
  def encode(%_{} = struct), do: struct |> Map.from_struct() |> encode()

  def encode(term) when is_map(term) do
    Map.new(term, fn {key, value} -> {json_key(key), encode(value)} end)
  end

  def encode(term), do: inspect(term)

  defp json_key(key) do
    case encode(key) do
      string when is_binary(string) -> string
      other when is_integer(other) or is_float(other) -> to_string(other)
      other -> inspect(other)
    end
  end
end
