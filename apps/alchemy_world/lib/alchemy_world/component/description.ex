defmodule AlchemyWorld.Component.Description do
  @moduledoc """
  Display name and long text for a world hierarchy entity.

  `cast/1` accepts an atom-key or string-key map and returns
  `%{name: name, long_text: long_text}`. A missing field becomes `""`.
  A non-map input or a present non-string field returns
  `{:error, {:invalid_description, reason}}` and does not raise.
  """

  @behaviour Alchemy.Component

  @impl true
  def key, do: :description

  @impl true
  def schema_version, do: 1

  @impl true
  def persistence, do: :durable

  @impl true
  def cast(data) when is_map(data) do
    with {:ok, name} <- cast_string(data, :name),
         {:ok, long_text} <- cast_string(data, :long_text) do
      {:ok, %{name: name, long_text: long_text}}
    end
  end

  def cast(_data), do: {:error, {:invalid_description, :not_a_map}}

  @impl true
  def upgrade(_from_version, _data), do: {:error, :not_versioned}

  defp cast_string(data, key) do
    case fetch_field(data, key) do
      :error ->
        {:ok, ""}

      {:ok, value} when is_binary(value) ->
        if String.valid?(value) do
          {:ok, value}
        else
          {:error, {:invalid_description, {key, :not_storable}}}
        end

      {:ok, _value} ->
        {:error, {:invalid_description, {key, :not_a_string}}}
    end
  end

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
