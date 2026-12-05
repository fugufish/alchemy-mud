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
  handlers include subscriptions. Command aliases and other metadata are
  stored on the registration's `metadata` and are not executed here.

  `:event_handlers` registrations are executed: at startup each one becomes
  an `AlchemyCore.EventBus` subscription with id `{:plugin, owner, key}`. Its
  `module` implements `Alchemy.EventHandler`, and its metadata keys are
  documented in `Alchemy.Plugin.Registration`. An invalid event handler
  stops startup.

  There is no replacement policy in v1. Duplicate plugin IDs, duplicate
  `{type, key}` registrations, and two `:event_handlers` registrations that
  share a non-nil `exclusive` term are startup errors, never last-wins.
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
