defmodule Alchemy.Plugin.Registration do
  @moduledoc """
  One typed registry entry declared by a plugin manifest.

  The eight supported `type` atoms are `:protocol_handlers`, `:entity_types`,
  `:components`, `:commands`, `:rulesets`, `:event_handlers`,
  `:scheduled_systems`, and `:data_packages`. A `:commands` entry declared
  with `Alchemy.Command` stores verb metadata. The registry does not parse
  or execute it. Legacy
  command entries may still store aliases in `metadata`.

  `owner` must match the declaring manifest's plugin ID. `module` is the
  implementation module. `contract_version` is the core contract version this
  entry was declared against. The current contract is version 2
  (`Alchemy.Plugin.contract_version/0`). A registration that declares version
  1, or any other integer, is rejected.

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

  ## Entity types

  `:entity_types` names a module that implements `Alchemy.Entity`. The key is
  exactly `{owner, name}`: `name` is a non-nil atom and `owner` equals the
  manifest ID. The module must export `init/1`, `handle_event/2`, and
  `terminate/2`. An unloaded module is
  `{:invalid_entity_type, {:module_not_loaded, module}}`; missing callbacks
  are `{:invalid_entity_type, {:missing_callbacks, missing}}`.

  `metadata` must be a map. Only these keys are admitted; any other key fails
  with `{:invalid_entity_type, {:unknown_metadata_key, key}}`:

    * `:container` - boolean, default `false`. Any other value is
      `{:invalid_entity_type, {:invalid_container, value}}`.
    * `:components` - a proper list of unique non-nil atom component keys,
      default `[]`. A malformed list is
      `{:invalid_entity_type, {:invalid_components, value}}`, a non-atom entry
      is `{:invalid_entity_type, {:invalid_component_key, value}}`, and a
      repeated key is `{:invalid_entity_type, {:duplicate_component, key}}`.
    * `:persistence` - required. `:durable` or `:transient`. A missing or
      other value is `{:invalid_entity_type, {:invalid_persistence, value}}`
      (`nil` when the key is absent).
    * `:restart` - `{max_restarts, max_seconds}` of non-negative integers,
      default `{3, 5}`. Anything else is
      `{:invalid_entity_type, {:invalid_restart, value}}`.

  The loader stores metadata with those defaults filled in. After every
  configured manifest is accepted, each default component key must exist in
  the global `:components` set. Plugin `requires` edges and plugin order are
  not consulted. A missing key fails with
  `{:invalid_entity_type, {:unknown_component, type_key, component_key}}`.
  A key that is not `{owner, name}` fails with
  `{:invalid_entity_type, {:invalid_key, key}}`. `plugins` is the declaring
  plugin and `key` is the entity type key.

  ## Components

  `:components` names a module that implements `Alchemy.Component`. The
  registration key is a non-nil atom and must equal `key/0`. The module must
  export `key/0`, `schema_version/0`, `persistence/0`, `cast/1`, and
  `upgrade/2`. `schema_version/0` must return a positive integer.
  `persistence/0` must return `:durable` or `:transient`. Startup calls
  `key/0`, `schema_version/0`, and `persistence/0`; a raise or throw is
  reported and does not crash the loader.

  Failures use `{:invalid_component, detail}` with `plugins` set to the
  declaring plugin and `key` set to the registration key:

    * `{:invalid_key, key}` when the registration key is not a non-nil atom.
    * `{:module_not_loaded, module}` when the module cannot be loaded.
    * `{:missing_callbacks, missing}` when any required callback is absent.
      `missing` is a list of `{name, arity}`.
    * `{:key_mismatch, returned_key}` when `key/0` does not equal the
      registration key.
    * `{:invalid_schema_version, value}` when `schema_version/0` is not a
      positive integer.
    * `{:invalid_persistence, value}` when `persistence/0` is not `:durable`
      or `:transient`.
    * `{:callback_error, function, detail}` when one of those callbacks
      raises or throws.

  Two `:components` registrations that share a key use the existing duplicate
  `{type, key}` path (`{:duplicate_key, :components}`), naming both owners
  and the key. There is no second duplicate check for components.

  ## Data packages

  A `:data_packages` registration has key `{owner, name}`, where `owner` is
  the manifest ID and `name` passes `Alchemy.Data.valid_package?/1`.
  Metadata contains `:name`, a positive integer `:version`, and a
  `:snapshot` pair `{module, function}` exporting `function/1`. An optional
  `:owner` must equal the manifest ID; other metadata keys are rejected.
  The loader checks the snapshot export at startup but does not call it.

  Invalid entries fail with `{:invalid_data_package, detail}` and the
  registration key. Details are `{:invalid_key, key}`, `{:invalid_name, name}`,
  `{:invalid_version, version}`, `{:invalid_snapshot, snapshot}`,
  `{:snapshot_not_exported, {module, function, 1}}`,
  `{:owner_mismatch, owner}`, `{:unknown_metadata_key, key}`, or
  `{:invalid_metadata, metadata}`. An exact repeated key fails through the
  generic `{:duplicate_key, :data_packages}` path first. Package names that
  match ignoring ASCII case conflict even across different owners, with
  `{:data_package_conflict, first_name, owners_in_load_order}`.

  ## Commands

  `:commands` names a module that uses `Alchemy.Command`. The key is exactly
  `{owner, name}`: `name` is a non-nil atom and `owner` equals the manifest
  ID. `Alchemy.Command.registrations/2` builds these entries.
  `contract_version` is `Alchemy.Plugin.contract_version/0`. The module
  supplies `run/2`. Core does not parse input, expand aliases, evaluate
  guards, or call `run/2` from this registration.

  `Alchemy.Command.registrations/2` emits `metadata` as exactly this
  four-field map:

    * `:verbs` - a non-empty list of unique non-empty strings with no
      whitespace. Matching is exact. `"l"` matches only when it is listed.
      `"lo"` does not gain a prefix meaning.
    * `:syntax` - a string or `nil`.
    * `:overrides` - `nil`, or `{owner, name}` of another command. An
      override does not change the registration key.
    * `:variant` - a boolean. A variant must not also set `:overrides`.

  The loader accepts compatible direct registrations as well. Omitted
  `:syntax` and `:overrides` default to `nil`, and omitted `:variant`
  defaults to `false`. Extra keys are ignored.

  A registration without `:verbs` is a legacy entry. It stays addressable
  under `:commands` and contributes no verb-table row.

  The verb table is built at startup, before any listener opens. Load order
  never selects a winner, and there is no numeric priority. A duplicate
  `{type, key}` still fails before verb resolution.

  When two or more commands claim the same verb:

    * the startup error is `{:verb_conflict, verb, claimants}`
    * unless one command's `:overrides` names the sole other claimant and
      that owner is on the declaring manifest's direct `requires` list, in
      which case that command wins. An override cannot settle a verb between
      two commands of the same plugin. Three or more claimants need
      `:command_overrides` or `variant: true` on every claimant. A mix of
      `variant: true` and ordinary claimants still conflicts, even with an
      override.
    * or runtime config `:command_overrides` under `:alchemy_runtime`, a map
      of verb strings to `{owner, name}`. The value is `{owner, name}` and
      must already claim the verb; that claimant is selected. Naming a
      claimant of a verb whose claimants are all `variant: true` fails with
      `{:command_override_conflict, verb, detail}` instead of selecting one.
      `detail` includes the configured key and the variant keys.

  A runtime entry that names a different claimant from a valid
  command-level winner fails with `{:command_override_conflict, verb, detail}`.
  A wrong-owner key or malformed command metadata fails with
  `{:invalid_command, detail}`. Malformed runtime config, or a target that
  is absent or does not claim the verb, fails with
  `{:invalid_command_override, detail}`.

  Commands may share a verb when every claimant sets `variant: true`,
  including a single claimant. The verb table keeps them as a list in plugin
  dependency order, including the loader's configured-order tie-break among
  unrelated plugins. A runtime `command_overrides` entry does not pick one
  of them. A mix of
  `variant: true` and ordinary claimants conflicts with
  `{:verb_conflict, verb, claimants}`, even with an override.

  A duplicate `{type, key}` is a startup error, and so are two
  `:event_handlers` registrations that share a non-nil `:exclusive` term
  (`{:duplicate_exclusive_key, :event_handlers}`). Verb overrides never
  replace that duplicate-key failure.
  """

  @types [
    :protocol_handlers,
    :entity_types,
    :components,
    :commands,
    :rulesets,
    :event_handlers,
    :scheduled_systems,
    :data_packages
  ]

  @type type ::
          :protocol_handlers
          | :entity_types
          | :components
          | :commands
          | :rulesets
          | :event_handlers
          | :scheduled_systems
          | :data_packages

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
  The eight registration type atoms supported by contract version 2.
  """
  @spec types() :: [type(), ...]
  def types, do: @types
end
