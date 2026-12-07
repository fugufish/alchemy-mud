defmodule Alchemy.Component do
  @moduledoc """
  Behaviour for an entity component.

  A component module names its key, its current schema version, and whether
  it is persisted. `key/0` is stored as `Atom.to_string/1` of the atom.

  `cast/1` accepts a map with string keys or atom keys and returns the
  in-memory map, which uses atom keys. It is called for every validating
  write (`Alchemy.Entity.Components.put/3` and `update/3`) and on load, where
  it receives the string-key map decoded from storage. It must not create
  atoms from stored keys.

  `upgrade/2` steps stored data exactly one version, from `from_version` to
  `from_version + 1`. It receives and returns a string-key map. The store
  calls it once per step until the data reaches `schema_version/0`, then
  calls `cast/1`.

  Both callbacks run synchronously in the caller's process.
  """

  @doc "The atom this component is stored under on an entity."
  @callback key() :: atom()

  @doc "The current schema version of this component's data."
  @callback schema_version() :: pos_integer()

  @doc "`:durable` components are saved; `:transient` components are not."
  @callback persistence() :: :durable | :transient

  @doc "Normalises a string-key or atom-key map into the atom-key in-memory map."
  @callback cast(data :: map()) :: {:ok, map()} | {:error, term()}

  @doc "Upgrades string-key stored data from `from_version` by exactly one version."
  @callback upgrade(from_version :: pos_integer(), data :: map()) ::
              {:ok, map()} | {:error, term()}
end
