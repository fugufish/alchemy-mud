defmodule AlchemyCore.Action do
  @moduledoc """
  Resolves, audits, and dispatches one action to its applying entity.

  The audit row is committed before dispatch. Its `applied` status means the
  entity handler acknowledged the dispatch in memory; it does not promise a
  durable component flush. An attempted dispatch that fails stays unapplied
  for reconciliation, because the entity may already have handled it.
  A concurrent call with the same idempotency key while the first dispatch is
  still in progress returns `:needs_reconciliation` and does not apply again.
  If two `perform/3` calls race to insert the same key, the insert loser can
  dispatch the winner's stored resolution; the winner then gets
  `:needs_reconciliation`. The action is never applied twice.
  An unknown idempotency key returns `:invalid_options` with `detail: :not_found`
  from both `apply/2` and `replay/2`.
  """

  import Kernel, except: [apply: 2]

  alias Alchemy.Dice.{Rng, Trace}
  alias Alchemy.Ruleset.Resolution
  alias AlchemyCore.{ActionAudit, EventBus, Ruleset}
  alias AlchemyCore.Action.Error

  @doc "Resolves and audits an action, then applies it once by idempotency key."
  @spec perform(map(), map(), keyword()) ::
          {:ok, ActionAudit.t()} | {:ok, :already_applied, ActionAudit.t()} | {:error, Error.t()}
  def perform(intent, snapshot, opts) do
    key = Keyword.get(opts, :idempotency_key)
    repo = Keyword.get(opts, :repo, Alchemy.Repo)

    with :ok <- validate_options(intent, opts),
         nil <- ActionAudit.get_by_key(repo, key) do
      actor_id = stringify(intent.actor)
      action_id = Ecto.UUID.generate()
      rng = if Keyword.has_key?(opts, :seed), do: Rng.seed(opts[:seed]), else: Rng.new()
      resolver = Keyword.get(opts, :resolver, Ruleset)
      context = roll_context(intent, rng, action_id, actor_id)

      case resolver.resolve(intent, snapshot, context) do
        {:ok, %Resolution{} = resolution} ->
          attrs = audit_attrs(intent, snapshot, opts, key, action_id, actor_id, rng, resolution)

          case ActionAudit.insert(repo, attrs) do
            {:ok, %ActionAudit{}} -> apply(key, opts)
            {:ok, :conflict} -> apply(key, opts)
            {:error, reason} -> error(:audit_insert_failed, key, action_id, actor_id, reason)
          end

        {:error, reason} ->
          error(:resolve_failed, key, action_id, actor_id, reason)
      end
    else
      %ActionAudit{} -> apply(key, opts)
      {:error, %Error{} = reason} -> {:error, reason}
    end
  end

  @doc "Claims and dispatches one fresh audited action without holding a DB lock during dispatch."
  @spec apply(String.t(), keyword()) ::
          {:ok, ActionAudit.t()} | {:ok, :already_applied, ActionAudit.t()} | {:error, Error.t()}
  def apply(key, opts \\ []) do
    repo = Keyword.get(opts, :repo, Alchemy.Repo)

    case ActionAudit.claim_for_dispatch(repo, key) do
      {:ok, :already_applied, record} ->
        {:ok, :already_applied, record}

      {:ok, :needs_reconciliation, record} ->
        record_error(:needs_reconciliation, record)

      {:ok, :claimed, record} ->
        resolution = ActionAudit.decode_term(record.resolution)
        timeout = Keyword.get(opts, :dispatch_timeout)

        dispatch_result =
          EventBus.dispatch(
            %{
              type: :action_apply,
              schema_version: 1,
              source: __MODULE__,
              target: {:entity, record.apply_to_id},
              payload: %{
                idempotency_key: key,
                action_id: record.action_id,
                actor_id: record.actor_id,
                outcome: resolution.outcome,
                change_requests: resolution.change_requests,
                events: resolution.events
              }
            },
            if(timeout, do: [timeout: timeout], else: [])
          )

        settle(repo, record, dispatch_result)

      {:error, :not_found} ->
        error(:invalid_options, key, nil, nil, :not_found)

      {:error, reason} ->
        error(:audit_update_failed, key, nil, nil, reason)
    end
  end

  @doc "Re-resolves the stored intent and snapshot when both version gates match."
  @spec replay(String.t() | ActionAudit.t(), keyword()) ::
          {:ok, %{outcome: term(), trace: map()}} | {:error, Error.t()}
  def replay(key_or_record, opts \\ []) do
    repo = Keyword.get(opts, :repo, Alchemy.Repo)
    resolver = Keyword.get(opts, :resolver, Ruleset)

    record =
      case key_or_record do
        %ActionAudit{} = row -> row
        key -> ActionAudit.get_by_key(repo, key)
      end

    case record do
      nil -> error(:invalid_options, key_or_record, nil, nil, :not_found)
      row -> replay_record(row, resolver)
    end
  end

  defp replay_record(record, resolver) do
    stored_rng = %{algorithm: record.rng_algorithm, version: record.rng_version}
    current_rng = Rng.current()

    if stored_rng != %{current_rng | algorithm: stringify(current_rng.algorithm)} do
      record_error(:rng_version_unavailable, record, %{stored: stored_rng, current: current_rng})
    else
      replay_ruleset(record, resolver)
    end
  end

  defp replay_ruleset(record, resolver) do
    stored = %{
      ruleset_id: record.ruleset_id,
      ruleset_version: record.ruleset_version,
      content_version: record.content_version
    }

    case resolver.active_version() do
      {:ok, current} ->
        if stored == %{current | ruleset_id: stringify(current.ruleset_id)} do
          %{intent: intent, snapshot: snapshot} = ActionAudit.decode_term(record.replay_input)
          rng = Rng.seed(record.seed)
          context = roll_context(intent, rng, record.action_id, record.actor_id)

          case resolver.resolve(intent, snapshot, context) do
            {:ok, %Resolution{} = resolution} ->
              {:ok, encoded_result(resolution, rng)}

            {:error, reason} ->
              record_error(:resolve_failed, record, reason)
          end
        else
          record_error(:ruleset_version_unavailable, record, %{stored: stored, current: current})
        end

      {:error, current} ->
        record_error(:ruleset_version_unavailable, record, %{stored: stored, current: current})
    end
  end

  defp validate_options(intent, opts) do
    key = Keyword.get(opts, :idempotency_key)
    intent_field = if is_map(intent), do: invalid_intent_field(intent)

    cond do
      not is_binary(key) or byte_size(key) == 0 ->
        error(:invalid_options, key, nil, nil, :idempotency_key)

      not is_map(intent) or not Map.has_key?(intent, :actor) or is_nil(intent.actor) ->
        error(:invalid_options, key, nil, nil, :actor)

      Keyword.has_key?(opts, :seed) ->
        case Rng.validate_seed(opts[:seed]) do
          :ok ->
            validate_intent_field(key, intent, intent_field)

          {:error, reason} ->
            error(:invalid_options, key, nil, stringify(intent.actor), {:seed, reason})
        end

      true ->
        validate_intent_field(key, intent, intent_field)
    end
  end

  defp validate_intent_field(_key, _intent, nil), do: :ok

  defp validate_intent_field(key, intent, field),
    do: error(:invalid_options, key, nil, stringify(intent.actor), {:intent, field})

  defp invalid_intent_field(intent) do
    cond do
      not is_atom(Map.get(intent, :ruleset_id)) or is_nil(Map.get(intent, :ruleset_id)) ->
        :ruleset_id

      not positive_integer?(Map.get(intent, :ruleset_version)) ->
        :ruleset_version

      not positive_integer?(Map.get(intent, :content_version)) ->
        :content_version

      not valid_action?(Map.get(intent, :action)) ->
        :action

      true ->
        nil
    end
  end

  defp valid_action?(%{id: id, version: version}) do
    is_atom(id) and not is_nil(id) and positive_integer?(version)
  end

  defp valid_action?(_), do: false
  defp positive_integer?(value), do: is_integer(value) and value > 0

  defp audit_attrs(intent, snapshot, opts, key, action_id, actor_id, rng, resolution) do
    %{
      idempotency_key: key,
      action_id: action_id,
      actor_id: actor_id,
      apply_to_id: stringify(Keyword.get(opts, :apply_to, intent.actor)),
      ruleset_id: stringify(intent.ruleset_id),
      ruleset_version: intent.ruleset_version,
      content_version: intent.content_version,
      action_kind: stringify(intent.action.id),
      action_kind_version: intent.action.version,
      rng_algorithm: stringify(rng.algorithm),
      rng_version: rng.version,
      seed: rng.seed,
      trace: encoded_result(resolution, rng).trace,
      outcome: ActionAudit.json_safe(resolution.outcome),
      resolution: ActionAudit.encode_term(resolution),
      replay_input: ActionAudit.encode_term(%{intent: intent, snapshot: snapshot})
    }
  end

  defp encoded_result(resolution, rng) do
    outcome = ActionAudit.json_safe(resolution.outcome)

    rng_data =
      rng
      |> Rng.describe()
      |> ActionAudit.json_safe()
      |> Map.put("seed", Base.encode16(rng.seed, case: :lower))

    %{
      outcome: outcome,
      trace: %{
        "rng" => rng_data,
        "rolls" => Enum.map(resolution.traces, &Trace.to_map/1),
        "outcome" => outcome
      }
    }
  end

  defp roll_context(intent, rng, action_id, actor_id) do
    %{
      rng: rng,
      action_id: action_id,
      actor_id: actor_id,
      ruleset_id: intent.ruleset_id,
      ruleset_version: intent.ruleset_version
    }
  end

  defp settle(repo, record, {:ok, _, [{{:entity, id}, reply} | _]} = result)
       when id == record.apply_to_id do
    if acknowledged?(reply) do
      case ActionAudit.mark_applied(repo, record) do
        {:ok, updated} ->
          {:ok, updated}

        {:error, reason} ->
          failed_record =
            case ActionAudit.record_error(repo, record, {:mark_applied_failed, reason}) do
              {:ok, updated} -> updated
              {:error, _} -> record
            end

          record_error(:audit_update_failed, failed_record, reason)
      end
    else
      settle_failed(repo, record, result)
    end
  end

  defp settle(repo, record, result), do: settle_failed(repo, record, result)

  defp settle_failed(repo, record, result) do
    reason =
      case result do
        {:ok, _, [{{:entity, _}, reply} | _]} -> {:entity_reply, reply}
        {:error, detail} -> detail
        other -> other
      end

    case ActionAudit.record_error(repo, record, reason) do
      {:ok, updated} -> record_error(:dispatch_failed, updated, reason)
      {:error, update_reason} -> record_error(:dispatch_failed, record, {reason, update_reason})
    end
  end

  defp acknowledged?(:ok), do: true
  defp acknowledged?({:ok, _}), do: true
  defp acknowledged?(_), do: false

  defp stringify(value) when is_binary(value), do: value
  defp stringify(value) when is_atom(value), do: Atom.to_string(value)
  defp stringify(value), do: inspect(value)

  defp record_error(reason, record, detail \\ nil) do
    error(reason, record.idempotency_key, record.action_id, record.actor_id, detail, record)
  end

  defp error(reason, key, action_id, actor_id, detail, record \\ nil) do
    {:error,
     %Error{
       reason: reason,
       idempotency_key: key,
       action_id: action_id,
       actor_id: actor_id,
       detail: detail,
       record: record
     }}
  end
end
