defmodule Alchemy.Ruleset do
  @moduledoc """
  Behaviour for a game ruleset plugin.

  A plugin registers its implementation as a `:rulesets` registration. At
  boot one registration is selected; callers reach it only through
  `AlchemyCore.Ruleset`. Core defines no game formulas or game-specific
  component fields: all of those live in the implementing plugin.

  ## Identity and versions

  `id/0` names the ruleset. `version/0` is its positive schema version and
  `content_version/0` the positive version of the content it resolves
  against. Every rules-owned character record carries `:ruleset_id` and
  `:ruleset_version`.

  ## Actions and effects

  `action_kinds/0` and `effect_kinds/0` return descriptors
  `%{id: atom(), version: pos_integer()}`. Identifiers are named and
  versioned; module names are not identifiers. An intent names one action
  and zero or more effects with the same shape:

      %{
        action: %{id: atom(), version: pos_integer()},
        effects: [%{id: atom(), version: pos_integer()}],
        ruleset_id: atom(),
        ruleset_version: pos_integer(),
        content_version: pos_integer(),
        actor: term(),
        target: term()
      }

  The facade rejects an undeclared action or effect and a version mismatch
  before `resolve/3` runs.

  ## Resolution

  `resolve/3` is pure. It reads the intent, an immutable snapshot, and a
  roll context, and returns an outcome plus component change requests and
  events. The action pipeline supplies
  `%{rng: Alchemy.Dice.Rng.t(), action_id: String.t(), actor_id: term(), ruleset_id: atom(), ruleset_version: pos_integer()}`
  as the roll context. A ruleset threads `rng` through successive
  `Alchemy.Dice.roll/2` calls and returns their traces in order. It must not
  write components, persist, or emit events.
  """

  @type descriptor :: %{required(:id) => atom(), required(:version) => pos_integer()}
  @type intent :: %{
          required(:action) => descriptor(),
          required(:effects) => [descriptor()],
          required(:ruleset_id) => atom(),
          required(:ruleset_version) => pos_integer(),
          required(:content_version) => pos_integer(),
          optional(:actor) => term(),
          optional(:target) => term()
        }
  @type character :: map()
  @type snapshot :: map()
  @type roll_context :: %{
          required(:rng) => Alchemy.Dice.Rng.t(),
          required(:action_id) => String.t(),
          required(:actor_id) => term(),
          required(:ruleset_id) => atom(),
          required(:ruleset_version) => pos_integer()
        }
  @type resolution ::
          Alchemy.Ruleset.Resolution.t()
          | %{
              required(:outcome) => term(),
              required(:change_requests) => [map()],
              required(:events) => [map()],
              optional(:traces) => [Alchemy.Dice.Trace.t()]
            }

  @callback id() :: atom()
  @callback version() :: pos_integer()
  @callback content_version() :: pos_integer()

  @doc "Ordered character creation steps, each a map with at least `:id` and `:version`."
  @callback creation_steps() :: [map()]

  @doc "Validates a rules-owned character record."
  @callback validate_character(character()) :: :ok | {:error, term()}

  @doc "Initial component data for a new character."
  @callback initial_components(character()) :: {:ok, map()} | {:error, term()}

  @doc "Derived values computed from a snapshot."
  @callback derive(snapshot()) :: {:ok, map()} | {:error, term()}

  @callback action_kinds() :: [descriptor()]
  @callback effect_kinds() :: [descriptor()]

  @doc "Resolves an intent purely. See the moduledoc."
  @callback resolve(intent(), snapshot(), roll_context()) ::
              {:ok, resolution()} | {:error, term()}
end
