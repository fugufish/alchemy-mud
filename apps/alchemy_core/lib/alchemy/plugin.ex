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
  `:components`, `:commands`, `:rulesets`, `:event_handlers`,
  `:scheduled_systems`, and `:data_packages`
  (`Alchemy.Plugin.Registration.types/0`). Event
  handlers include subscriptions. A `:commands` module uses
  `Alchemy.Command`; its metadata is stored on the registration and is not
  parsed or executed here. Legacy command entries may still store aliases
  in `metadata`.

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

  `:commands` verb resolution runs at startup, before any listener opens.
  `Alchemy.Command.registrations/2` stores exactly `%{verbs: verbs, syntax:
  syntax, overrides: overrides, variant: variant}`. The loader also accepts
  compatible direct registrations: omitted `:syntax` and `:overrides`
  default to `nil`, omitted `:variant` defaults to `false`, and extra keys
  are ignored. `verbs` is a non-empty list of unique non-empty strings with
  no whitespace. `syntax` is `nil` or a valid string. `overrides` is `nil`
  or `{owner, name}`. `variant` is a boolean. Two commands that claim the
  same verb fail with `{:verb_conflict, verb, claimants}` unless one
  command's `overrides` names the sole other claimant and that owner is on
  the declaring manifest's direct `requires` list. An override cannot settle
  a verb between two commands of the same plugin. Three or more claimants
  need runtime `:command_overrides` or `variant: true` on every claimant. A
  mix of variant and ordinary claimants still conflicts, even with an
  override. Runtime application env `:alchemy_runtime`,
  `:command_overrides` is a map of verb strings to `{owner, name}`. The
  value must already claim the verb and may select a claimant that is still
  in conflict. A runtime choice that contradicts a valid command-level
  override, or that names a claimant of a verb whose claimants are all
  `variant: true`, fails with `{:command_override_conflict, verb, detail}`.
  For an all-variant verb, `detail` includes the configured key and the
  variant keys, and the ordered list is not narrowed. A malformed command
  registration fails with `{:invalid_command, detail}`. A malformed runtime
  override, or a target that is missing or does not claim the verb, fails
  with `{:invalid_command_override, detail}`. Claimants may share a verb
  when every one sets `variant: true`, including a single variant claimant;
  they stay in plugin dependency order as a list and must not also set
  `overrides`. Load order never selects a winner, and there is no
  last-loaded-wins or numeric priority. Entries without
  `:verbs` are legacy and add no verb rows. `Alchemy.Plugin.Registration`
  records the same contract.

  Duplicate plugin IDs and duplicate `{type, key}` registrations are
  startup errors. So are two `:event_handlers` registrations that share a
  non-nil `exclusive` term. An override does not change the command key
  `{owner, name}`, and it does not replace the duplicate-key failure.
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
