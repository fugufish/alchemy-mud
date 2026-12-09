defmodule AlchemyCore.ContentRegistry do
  @moduledoc "Read and publish validated content in the plugin supervisor's ETS table."

  @content_tag :__content__

  @doc "Returns one active content record, or `:error` when absent."
  @spec fetch(term(), :ets.table()) :: {:ok, Alchemy.Content.t()} | :error
  def fetch(id, table \\ AlchemyCore.PluginRegistry.table_name()) do
    case :ets.lookup(table, {@content_tag, id}) do
      [{_, record}] -> {:ok, record}
      [] -> :error
    end
  rescue
    ArgumentError -> :error
  end

  @doc "Returns every active content record, or `[]` when the table is absent."
  @spec all(:ets.table()) :: [Alchemy.Content.t()]
  def all(table \\ AlchemyCore.PluginRegistry.table_name()) do
    :ets.match_object(table, {{@content_tag, :_}, :_})
    |> Enum.map(fn {_key, record} -> record end)
  rescue
    ArgumentError -> []
  end

  @doc "Publishes an already validated batch with unique ids in one ETS insert."
  @spec publish(:ets.table(), [Alchemy.Content.t()]) :: :ok
  def publish(table, records) when is_list(records) do
    rows = Enum.map(records, &{{@content_tag, &1.id}, &1})
    true = :ets.insert(table, rows)
    :ok
  end
end
