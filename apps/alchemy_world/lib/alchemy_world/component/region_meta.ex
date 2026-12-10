defmodule AlchemyWorld.Component.RegionMeta do
  @moduledoc """
  Generic scope and tags for an area or a zone.

  `cast/1` accepts an atom-key or string-key map and returns
  `%{scope: scope, tags: tags}`. A missing scope becomes `nil` and missing
  tags become `%{}`. Nested tag map keys are normalised to strings, including
  maps inside lists, so a JSON reload casts back to the same state. A tag
  value must be a valid UTF-8 binary, a number, `true`, `false`, `nil`, or a
  list or map of those values. Anything else, including other atoms, structs,
  tuples, and pids, returns `{:error, {:invalid_region_meta, :tag_value}}`.
  A non-map input, a non-string scope, or a tags value that is not a plain
  map returns `{:error, {:invalid_region_meta, reason}}`. A struct in any of
  those positions is rejected the same way and is not enumerated. A tag key
  that is not an atom or a valid UTF-8 string returns
  `{:error, {:invalid_region_meta, :tag_key}}`. `cast/1` does not raise.
  """

  @behaviour Alchemy.Component

  @impl true
  def key, do: :region_meta

  @impl true
  def schema_version, do: 1

  @impl true
  def persistence, do: :durable

  @impl true
  def cast(data) when is_map(data) and not is_struct(data) do
    with {:ok, scope} <- cast_scope(data),
         {:ok, tags} <- cast_tags(data) do
      {:ok, %{scope: scope, tags: tags}}
    end
  end

  def cast(_data), do: {:error, {:invalid_region_meta, :not_a_map}}

  @impl true
  def upgrade(_from_version, _data), do: {:error, :not_versioned}

  defp cast_scope(data) do
    case fetch_field(data, :scope) do
      :error ->
        {:ok, nil}

      {:ok, nil} ->
        {:ok, nil}

      {:ok, value} when is_binary(value) ->
        if String.valid?(value) do
          {:ok, value}
        else
          {:error, {:invalid_region_meta, :scope}}
        end

      {:ok, value} when is_struct(value) ->
        {:error, {:invalid_region_meta, :scope}}

      {:ok, _value} ->
        {:error, {:invalid_region_meta, :scope}}
    end
  end

  defp cast_tags(data) do
    case fetch_field(data, :tags) do
      :error -> {:ok, %{}}
      {:ok, tags} when is_map(tags) and not is_struct(tags) -> stringify_keys(tags)
      {:ok, _tags} -> {:error, {:invalid_region_meta, :tags}}
    end
  end

  defp stringify_keys(map) do
    Enum.reduce_while(map, {:ok, %{}}, fn {key, value}, {:ok, acc} ->
      with {:ok, string_key} <- tag_key(key),
           {:ok, normalized} <- normalize_value(value) do
        {:cont, {:ok, Map.put(acc, string_key, normalized)}}
      else
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp normalize_value(value) when is_map(value) and not is_struct(value),
    do: stringify_keys(value)

  defp normalize_value(value) when is_list(value), do: normalize_list(value, [])

  defp normalize_value(value) when is_binary(value) do
    if String.valid?(value) do
      {:ok, value}
    else
      {:error, {:invalid_region_meta, :tag_value}}
    end
  end

  defp normalize_value(value) when is_number(value) or is_boolean(value) or is_nil(value) do
    {:ok, value}
  end

  defp normalize_value(_value), do: {:error, {:invalid_region_meta, :tag_value}}

  defp normalize_list([], acc), do: {:ok, Enum.reverse(acc)}

  defp normalize_list([head | tail], acc) when is_list(tail) do
    case normalize_value(head) do
      {:ok, normalized} -> normalize_list(tail, [normalized | acc])
      {:error, reason} -> {:error, reason}
    end
  end

  defp normalize_list(_improper, _acc), do: {:error, {:invalid_region_meta, :tag_value}}

  defp tag_key(key) when is_atom(key), do: {:ok, Atom.to_string(key)}

  defp tag_key(key) when is_binary(key) do
    if String.valid?(key) do
      {:ok, key}
    else
      {:error, {:invalid_region_meta, :tag_key}}
    end
  end

  defp tag_key(_key), do: {:error, {:invalid_region_meta, :tag_key}}

  defp fetch_field(data, key) when is_atom(key) do
    case data do
      %{^key => value} ->
        {:ok, value}

      _ ->
        string_key = Atom.to_string(key)

        case data do
          %{^string_key => value} -> {:ok, value}
          _ -> :error
        end
    end
  end
end
