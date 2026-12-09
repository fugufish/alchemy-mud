defmodule Alchemy.Content do
  @moduledoc """
  Neutral content data consumed by a selected ruleset.

  A record has a stable `:id`, `:kind`, and `:content_version`. Its
  capabilities describe versioned actions and effects, tags, and targets.
  `:ruleset_refs` holds opaque ruleset-owned identifiers; a record with
  nonempty references must declare `:ruleset_id`.
  """

  @type descriptor :: %{required(:id) => atom(), required(:version) => pos_integer()}
  @type capability :: %{
          required(:action) => descriptor(),
          required(:effects) => [descriptor()],
          required(:tags) => [atom()],
          required(:target) => map()
        }
  @type t :: %{
          required(:id) => term(),
          required(:kind) => atom(),
          required(:content_version) => pos_integer(),
          required(:capabilities) => [capability()],
          optional(:ruleset_id) => atom(),
          optional(:ruleset_refs) => map()
        }
end
