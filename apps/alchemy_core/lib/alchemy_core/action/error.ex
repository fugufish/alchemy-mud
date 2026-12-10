defmodule AlchemyCore.Action.Error do
  @moduledoc """
  Failure from the audited action pipeline.

  `:invalid_options` rejects input before resolution; malformed intent fields
  use `detail: {:intent, field}`. It also reports an unknown idempotency key
  with `detail: :not_found` from `apply/2` and `replay/2`.
  `:resolve_failed` leaves no audit row. `:audit_insert_failed` and
  `:audit_update_failed` mean the
  audit write failed. `:dispatch_failed` leaves a recorded, unapplied attempt;
  `:needs_reconciliation` refuses to dispatch that attempt again. Replay uses
  `:rng_version_unavailable` and `:ruleset_version_unavailable` when this
  build cannot reproduce a stored action.
  """

  defexception [:reason, :action_id, :actor_id, :idempotency_key, :detail, :record]

  @type t :: %__MODULE__{
          reason: atom(),
          action_id: String.t() | nil,
          actor_id: String.t() | nil,
          idempotency_key: String.t() | nil,
          detail: term(),
          record: AlchemyCore.ActionAudit.t() | nil
        }

  @impl true
  def message(%__MODULE__{} = error), do: inspect({error.reason, error.detail})
end
