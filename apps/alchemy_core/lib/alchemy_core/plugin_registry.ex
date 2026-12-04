defmodule AlchemyCore.PluginRegistry do
  @moduledoc """
  Read-only lookup of plugin registrations installed at boot.

  `AlchemyCore.PluginSupervisor` creates the named `:protected` ETS table and
  is the only writer. This module does not create, own, or mutate that table.
  `fetch/2` reads the production table from `table_name/0`. `fetch/3` reads an
  explicitly selected table. A missing table or a missing key returns `:error`
  and never raises an ETS exception.

  Each object is `{{type, key}, registration}`, where `registration` is an
  `%Alchemy.Plugin.Registration{}`. A plugin's `:plugin_manifest` module
  declares those entries from `manifest/0`. Event filters, execution mode,
  command aliases, and subscriptions stay in the registration's `metadata`;
  this module does not execute them.

  There is no replacement policy in v1. Duplicate `{type, key}` entries are
  rejected before installation. Lookup does not overwrite an entry or choose
  among duplicates.
  """

  @default_table __MODULE__

  @doc """
  Production ETS table name.

  `AlchemyCore.PluginSupervisor` creates this table unless a start option
  selects another name. This module only reads it.
  """
  @spec table_name() :: atom()
  def table_name, do: @default_table

  @doc """
  Returns the registration stored under `type` and `key` in the production table.
  """
  @spec fetch(atom(), term()) :: {:ok, Alchemy.Plugin.Registration.t()} | :error
  def fetch(type, key) when is_atom(type), do: fetch(type, key, table_name())

  @doc """
  Returns the registration stored under `type` and `key` in `table_name`.

  Returns `:error` when the table or the key is absent.
  """
  @spec fetch(atom(), term(), atom()) :: {:ok, Alchemy.Plugin.Registration.t()} | :error
  def fetch(type, key, table_name) when is_atom(type) and is_atom(table_name) do
    case lookup(table_name, {type, key}) do
      [{_stored_key, registration}] -> {:ok, registration}
      _missing -> :error
    end
  end

  # whereis/1 sees a missing table. lookup/2 can still raise ArgumentError if
  # the owner deletes the table before the read; that must stay `:error`.
  defp lookup(table_name, key) do
    case :ets.whereis(table_name) do
      :undefined ->
        []

      tid ->
        try do
          :ets.lookup(tid, key)
        rescue
          ArgumentError -> []
        end
    end
  end
end
