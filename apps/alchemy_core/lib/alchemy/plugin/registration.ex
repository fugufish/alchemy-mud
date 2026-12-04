defmodule Alchemy.Plugin.Registration do
  @moduledoc """
  One typed registry entry declared by a plugin manifest.

  The six supported `type` atoms are `:protocol_handlers`, `:entity_types`,
  `:commands`, `:rulesets`, `:event_handlers`, and `:scheduled_systems`.
  Commands include aliases and event handlers include subscriptions. Aliases,
  subscriptions, event filters, and execution mode are stored in `metadata`
  and are not executed by the registry or by this struct.

  `owner` must match the declaring manifest's plugin ID. `module` is the
  implementation module. `contract_version` is the core contract version this
  entry was declared against.

  There is no replacement policy in v1. A duplicate `{type, key}` is a startup
  error, never last-wins.
  """

  @types [
    :protocol_handlers,
    :entity_types,
    :commands,
    :rulesets,
    :event_handlers,
    :scheduled_systems
  ]

  @type type ::
          :protocol_handlers
          | :entity_types
          | :commands
          | :rulesets
          | :event_handlers
          | :scheduled_systems

  @type t :: %__MODULE__{
          type: type(),
          key: term(),
          owner: atom(),
          module: module(),
          contract_version: pos_integer(),
          metadata: term()
        }

  defstruct [
    :type,
    :key,
    :owner,
    :module,
    :contract_version,
    :metadata
  ]

  @doc """
  The six registration type atoms supported in v1.
  """
  @spec types() :: [type(), ...]
  def types, do: @types
end
