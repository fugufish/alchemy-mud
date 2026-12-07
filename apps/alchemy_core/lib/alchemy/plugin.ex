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
  `contract_version` equals `contract_version/0`. The current contract is
  version 2. A manifest or registration that declares version 1, or any
  other integer, is rejected.

  Supported registration types are `:protocol_handlers`, `:entity_types`,
  `:components`, `:commands`, `:rulesets`, `:event_handlers`, and
  `:scheduled_systems` (`Alchemy.Plugin.Registration.types/0`). Commands
  include aliases and event handlers include subscriptions. Command aliases
  and other metadata are stored on the registration's `metadata` and are not
  executed here.

  `:entity_types` registrations are validated at startup. The key is exactly
  `{owner, name}`: `name` is a non-nil atom and `owner` equals the manifest
  ID. `module` must export `Alchemy.Entity`'s `init/1`, `handle_event/2`, and
  `terminate/2`. `metadata` is a map that admits only these keys:

    * `:container` - boolean, default `false`.
    * `:components` - a proper list of unique non-nil atom component keys,
      default `[]`. Each key must be registered under `:components` by some
      configured plugin. The entity type's plugin does not have to `require`
      that plugin; the check is global and ignores plugin order.
    * `:persistence` - required. `:durable` or `:transient`.
    * `:restart` - `{max_restarts, max_seconds}` of non-negative integers,
      default `{3, 5}`.

  An invalid entity type stops startup with `{:invalid_entity_type, detail}`.

  `:components` registrations are validated at startup. The key is a non-nil
  atom. `module` must export `Alchemy.Component`'s `key/0`,
  `schema_version/0`, `persistence/0`, `cast/1`, and `upgrade/2`. `key/0`
  must equal the registration key, `schema_version/0` must be a positive
  integer, and `persistence/0` must be `:durable` or `:transient`. A callback
  that raises or throws becomes `{:invalid_component, detail}` and does not
  crash the loader. An invalid component stops startup.

  `:event_handlers` registrations are executed: at startup each one becomes
  an `AlchemyCore.EventBus` subscription with id `{:plugin, owner, key}`. Its
  `module` implements `Alchemy.EventHandler`, and its metadata keys are
  documented in `Alchemy.Plugin.Registration`. An invalid event handler
  stops startup.

  There is no replacement policy. Duplicate plugin IDs, duplicate
  `{type, key}` registrations, and two `:event_handlers` registrations that
  share a non-nil `exclusive` term are startup errors, never last-wins.
  """

  @contract_version 2

  @doc """
  Returns this plugin's manifest.
  """
  @callback manifest() :: Alchemy.Plugin.Manifest.t()

  @doc """
  Core plugin contract version.

  A manifest is compatible only when its `contract_version` equals this
  positive integer. The current contract is version 2.
  """
  @spec contract_version() :: pos_integer()
  def contract_version, do: @contract_version
end
