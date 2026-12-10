defmodule AlchemyWorld.Component.Slug do
  @moduledoc """
  Required content key for a world hierarchy entity.

  `cast/1` accepts an atom-key or string-key map and returns
  `%{value: value}` when `value` is a non-blank valid UTF-8 string. A missing
  value, a blank string, a non-string, or a non-map input returns
  `{:error, {:invalid_slug, reason}}` and does not raise. The accepted string
  is stored unchanged.
  """

  @behaviour Alchemy.Component

  @impl true
  def key, do: :slug

  @impl true
  def schema_version, do: 1

  @impl true
  def persistence, do: :durable

  @impl true
  def cast(data) when is_map(data) do
    case fetch_field(data, :value) do
      :error ->
        {:error, {:invalid_slug, :missing}}

      {:ok, value} when is_binary(value) ->
        cond do
          not String.valid?(value) -> {:error, {:invalid_slug, :not_storable}}
          String.trim(value) == "" -> {:error, {:invalid_slug, :blank}}
          true -> {:ok, %{value: value}}
        end

      {:ok, _value} ->
        {:error, {:invalid_slug, :not_a_string}}
    end
  end

  def cast(_data), do: {:error, {:invalid_slug, :not_a_map}}

  @impl true
  def upgrade(_from_version, _data), do: {:error, :not_versioned}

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
