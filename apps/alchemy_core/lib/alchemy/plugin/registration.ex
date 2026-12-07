defmodule Alchemy.Plugin.Registration do
  @moduledoc """
  One typed registry entry declared by a plugin manifest.

  The six supported `type` atoms are `:protocol_handlers`, `:entity_types`,
  `:commands`, `:rulesets`, `:event_handlers`, and `:scheduled_systems`.
  Commands include aliases, which are stored in `metadata` and are not
  executed by the registry or by this struct.

  `owner` must match the declaring manifest's plugin ID. `module` is the
  implementation module. `contract_version` is the core contract version this
  entry was declared against.

  ## Event handlers

  `AlchemyCore.EventBus` executes `:event_handlers` registrations. Each one
  becomes a subscription with id `{:plugin, owner, key}`. `module` must
  implement `Alchemy.EventHandler`, and `metadata` must be a map. These keys
  are read; any other key is ignored:

    * `:filter` (required) - `:all`, or a non-empty map with any of `:type`,
      `:topic` and `:target`. A present key matches by exact equality.
    * `:mode` (required) - `:sync` or `:async`.
    * `:order` - integer, default `0`. Orders `:sync` handlers.
    * `:exclusive` - any term except `nil`. Names a handler slot that only
      one plugin may fill.
    * `:queue_limit` - positive integer, default `1_000`. Used by `:async`.
    * `:config` - passed as the second argument of `handle_event/2`.
      Default `nil`.

  Handlers with the same filter never collide; each one runs. Because `key`
  is the registry identity, prefer plugin-namespaced keys such as
  `{:my_plugin, :on_say}`. An invalid event handler fails startup with
  `{:invalid_event_handler, detail}`.

  ## Scheduled systems

  `AlchemyCore.TickScheduler` runs `:scheduled_systems` registrations as
  systems with id `{owner, key}`. `module` must implement
  `Alchemy.EventHandler`; each eligible tick reaches its `handle_event/2` as
  a `:system_tick` event targeted at `{:scheduled_system, {owner, key}}`.
  `metadata` must be a map. These keys are read; any other key is ignored:

    * `:every` - positive integer, default `1`. The system receives tick
      `n` when `rem(n, every) == 0`.
    * `:config` - passed as the second argument of `handle_event/2`.
      Default `nil`.

  Each system gets a synchronous bus subscription with id
  `{:plugin, owner, {:scheduled_system, key}}`; an `:event_handlers`
  registration of the same plugin may not use the key
  `{:scheduled_system, key}`. An invalid scheduled system fails startup with
  `{:invalid_scheduled_system, detail}`.

  There is no replacement policy in v1. A duplicate `{type, key}` is a startup
  error, never last-wins, and so are two `:event_handlers` registrations that
  share a non-nil `:exclusive` term
  (`{:duplicate_exclusive_key, :event_handlers}`).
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
