defmodule Alchemy.Plugin do
  @moduledoc """
  Versioned behaviour for an Alchemy plugin.

  Each configured plugin is an OTP application atom. Its application
  environment key `:plugin_manifest` names the module that implements this
  behaviour. Core reads that key only for applications in the configured list.
  It does not scan modules or loaded applications, and it has no compile-time
  dependency on game plugins.

  The behaviour has one callback, `manifest/0`, which returns an
  `Alchemy.Plugin.Manifest`. A manifest is compatible only when its
  `contract_version` equals `contract_version/0`.

  Supported registration types are `:protocol_handlers`, `:entity_types`,
  `:commands`, `:rulesets`, `:event_handlers`, and `:scheduled_systems`
  (`Alchemy.Plugin.Registration.types/0`). Commands include aliases and event
  handlers include subscriptions. Event filters, execution mode, aliases, and
  subscriptions are stored on the registration's `metadata` and are not
  executed here.

  There is no replacement policy in v1. Duplicate plugin IDs and duplicate
  `{type, key}` registrations are startup errors, never last-wins.
  """

  @contract_version 1

  @doc """
  Returns this plugin's manifest.
  """
  @callback manifest() :: Alchemy.Plugin.Manifest.t()

  @doc """
  Core plugin contract version.

  A manifest is compatible only when its `contract_version` equals this
  positive integer.
  """
  @spec contract_version() :: pos_integer()
  def contract_version, do: @contract_version
end
