defmodule AlchemyFixturePlugin.Health do
  @moduledoc """
  Fixture `:health` component registered by the fixture plugin.

  `key/0` is `:health`, `schema_version/0` is `1`, and `persistence/0` is
  `:durable`. `cast/1` accepts a non-negative integer `hp` under an atom or
  string key.
  """

  @behaviour Alchemy.Component

  @impl true
  def key, do: :health

  @impl true
  def schema_version, do: 1

  @impl true
  def persistence, do: :durable

  @impl true
  def cast(%{hp: n}) when is_integer(n) and n >= 0, do: {:ok, %{hp: n}}
  def cast(%{"hp" => n}) when is_integer(n) and n >= 0, do: {:ok, %{hp: n}}
  def cast(_data), do: {:error, :invalid}

  @impl true
  def upgrade(_from_version, _data), do: {:error, :not_versioned}
end
