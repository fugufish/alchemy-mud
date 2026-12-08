defmodule AlchemyCore.Entity.Index.Tables do
  @moduledoc false

  use GenServer

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    :ets.new(:alchemy_entity_index, [
      :named_table,
      :ordered_set,
      :public,
      read_concurrency: true,
      write_concurrency: true
    ])

    :ets.new(:alchemy_entity_index_owners, [:named_table, :set, :public])
    {:ok, nil}
  end
end
