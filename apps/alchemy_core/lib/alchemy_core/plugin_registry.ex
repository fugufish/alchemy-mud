defmodule AlchemyCore.PluginRegistry do
  @moduledoc """
  Read-only lookup of plugin registrations installed at boot.

  `AlchemyCore.PluginSupervisor` creates the named `:protected` ETS table and
  is the only writer. This module does not create, own, or mutate that table.
  `fetch/2` reads the production table from `table_name/0`. `fetch/3` reads an
  explicitly selected table. A missing table or a missing key returns `:error`
  and never raises an ETS exception.

  Registration objects are `{{type, key}, registration}`, where `registration`
  is an `%Alchemy.Plugin.Registration{}`. A plugin's `:plugin_manifest` module
  declares those entries from `manifest/0`. This module does not execute
  registration `metadata`; `AlchemyCore.EventBus` executes `:event_handlers`
  registrations. `all/1` and `all/2` list every registration of one type.
  The table also holds internal `{{:__active__, role}, registration}` entries,
  written at startup by `AlchemyCore.RulesetSelection` and read via `active/1`.

  Duplicate `{type, key}` entries are rejected before installation. Lookup
  does not overwrite an entry or choose among duplicates.

  Resolved command verbs are stored as `{{:__verb__, verb}, entry}` rows,
  built by `AlchemyCore.CommandVerbTable`. `fetch_verb/1` reads them;
  validated content is stored as `{{:__content__, id}, record}` rows by
  `AlchemyCore.ContentRegistry`. `fetch/2,3` and `all/1,2` never return
  either internal row type.
  """

  @default_table __MODULE__
  @verb_tag :__verb__
  @content_tag :__content__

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
  def fetch(@verb_tag, _key, table_name) when is_atom(table_name), do: :error
  def fetch(@content_tag, _key, table_name) when is_atom(table_name), do: :error

  def fetch(type, key, table_name) when is_atom(type) and is_atom(table_name) do
    case lookup(table_name, {type, key}) do
      [{_stored_key, registration}] -> {:ok, registration}
      _missing -> :error
    end
  end

  @doc """
  Returns the registration selected at boot for `role`, such as `:ruleset`.

  The selection is stored under `{:__active__, role}`. Returns `:error` when
  nothing is selected or the table is absent.
  """
  @spec active(atom()) :: {:ok, Alchemy.Plugin.Registration.t()} | :error
  def active(role) when is_atom(role) do
    case lookup(table_name(), {:__active__, role}) do
      [{_stored_key, registration}] -> {:ok, registration}
      _missing -> :error
    end
  end

  @doc """
  Returns every registration of `type` in the production table.
  """
  @spec all(atom()) :: [Alchemy.Plugin.Registration.t()]
  def all(type) when is_atom(type), do: all(type, table_name())

  @doc """
  Returns every registration of `type` in `table_name`, in no defined order.

  Returns `[]` when the table is absent.
  """
  @spec all(atom(), atom()) :: [Alchemy.Plugin.Registration.t()]
  def all(@verb_tag, table_name) when is_atom(table_name), do: []
  def all(@content_tag, table_name) when is_atom(table_name), do: []

  def all(type, table_name) when is_atom(type) and is_atom(table_name) do
    case :ets.whereis(table_name) do
      :undefined ->
        []

      tid ->
        try do
          tid
          |> :ets.match_object({{type, :_}, :_})
          |> Enum.map(fn {_stored_key, registration} -> registration end)
        rescue
          ArgumentError -> []
        end
    end
  end

  @doc """
  Returns the resolved entry for an exact command `verb` in the production table.

  An ordinary verb is one registration. Any variant verb, including a
  single-claimant one, is a list.
  """
  @spec fetch_verb(String.t()) ::
          Alchemy.Plugin.Registration.t() | [Alchemy.Plugin.Registration.t()] | :error
  def fetch_verb(verb), do: fetch_verb(verb, table_name())

  @doc """
  Returns the resolved entry for an exact command `verb` in `table_name`.

  An ordinary verb is one registration. Any variant verb, including a
  single-claimant one, is an ordered list.
  Returns `:error` when the table or the verb is absent. There is no prefix match.
  """
  @spec fetch_verb(String.t(), atom()) ::
          Alchemy.Plugin.Registration.t() | [Alchemy.Plugin.Registration.t()] | :error
  def fetch_verb(verb, table_name) when is_atom(table_name) do
    case lookup(table_name, {@verb_tag, verb}) do
      [{_stored_key, entry}] -> entry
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
