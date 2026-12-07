defmodule AlchemyCore.Notifier.Store do
  @moduledoc "Postgres-backed queue operations. Each call uses the supplied repo."

  alias AlchemyCore.Notifier.Message

  @channel "alchemy_notifier"
  @query_timeout 2_000
  @inbound_cap_ms 300_000

  def inbound_cap_ms, do: @inbound_cap_ms

  @columns ~w(id direction route_key sequence message_type payload schema_version session_id session_incarnation state attempts postponements failure_count lease_owner)
  @column_atoms Enum.zip(@columns, [
                  :id,
                  :direction,
                  :route_key,
                  :sequence,
                  :message_type,
                  :payload,
                  :schema_version,
                  :session_id,
                  :session_incarnation,
                  :state,
                  :attempts,
                  :postponements,
                  :failure_count,
                  :lease_owner
                ])
                |> Map.new()
  @column_atoms Map.put(@column_atoms, "age_ms", :age_ms)

  def enqueue(repo, attrs, opts \\ []) do
    with {:ok, message} <- Message.new(attrs) do
      id = Ecto.UUID.generate()
      ttl_ms = Keyword.get(opts, :outbound_ttl_ms, 300_000)

      try do
        case repo.transaction(
               fn ->
                 %{rows: [[sequence]]} =
                   repo.query!(
                     """
                     INSERT INTO notifier_routes (route_key, last_sequence) VALUES ($1, 1)
                     ON CONFLICT (route_key) DO UPDATE
                     SET last_sequence = notifier_routes.last_sequence + 1
                     RETURNING last_sequence
                     """,
                     [message.route_key],
                     timeout: @query_timeout
                   )

                 repo.query!(
                   """
                   INSERT INTO notifier_messages
                     (id, direction, route_key, sequence, message_type, payload, schema_version,
                      session_id, session_incarnation, state, available_at, expires_at,
                      inserted_at, updated_at)
                   VALUES ($1, $2, $3, $4, $5, $6::text::jsonb, $7, $8, $9,
                           'pending', clock_timestamp(),
                           CASE WHEN $2 = 'outbound' THEN
                             clock_timestamp() + $10::bigint * interval '1 millisecond'
                           ELSE NULL END,
                           clock_timestamp(), clock_timestamp())
                   """,
                   [
                     id,
                     message.direction,
                     message.route_key,
                     sequence,
                     message.message_type,
                     message.payload,
                     message.schema_version,
                     message.session_id,
                     message.session_incarnation,
                     ttl_ms
                   ],
                   timeout: @query_timeout
                 )

                 repo.query!("SELECT pg_notify($1, $2)", [@channel, id], timeout: @query_timeout)
                 %{id: id, route_key: message.route_key, sequence: sequence}
               end,
               timeout: @query_timeout
             ) do
          {:ok, result} -> {:ok, result}
          {:error, error} -> {:error, {:database, error}}
        end
      rescue
        error in [Postgrex.Error, DBConnection.ConnectionError] ->
          {:error, {:database, error}}
      end
    end
  end

  @doc "Claim one eligible route head. The returned owner token guards every later transition."
  def claim(
        repo,
        lease_ms \\ 30_000,
        outbound_ttl_ms \\ 300_000,
        bus_ready? \\ true,
        inbound_cap_ms \\ @inbound_cap_ms
      ) do
    owner = Ecto.UUID.generate()

    query(
      repo,
      """
      WITH candidate AS (
        SELECT m.id
        FROM notifier_messages AS m
        WHERE m.state = 'pending'
          AND m.available_at <= clock_timestamp()
          AND (m.expires_at IS NULL OR m.expires_at > clock_timestamp())
          AND (m.direction <> 'outbound' OR
               m.inserted_at + $3::bigint * interval '1 millisecond' > clock_timestamp())
          AND ($4::boolean OR m.direction <> 'inbound' OR
               m.inserted_at <= clock_timestamp() - $5::bigint * interval '1 millisecond')
          AND NOT EXISTS (
            SELECT 1 FROM notifier_messages AS earlier
            WHERE earlier.route_key = m.route_key
              AND earlier.sequence < m.sequence
              AND earlier.state IN ('pending', 'leased')
          )
        ORDER BY m.available_at, m.inserted_at, m.id
        FOR UPDATE OF m SKIP LOCKED
        LIMIT 1
      )
      UPDATE notifier_messages AS m
      SET state = 'leased', lease_owner = $1::text::uuid,
          lease_expires_at = clock_timestamp() + $2::bigint * interval '1 millisecond',
          attempts = attempts + 1, updated_at = clock_timestamp()
      FROM candidate WHERE m.id = candidate.id
      RETURNING #{returning("m", age: true)}
      """,
      [owner, lease_ms, outbound_ttl_ms, bus_ready?, inbound_cap_ms]
    )
    |> one()
  end

  def ack(repo, id, owner) do
    transition(
      repo,
      """
      UPDATE notifier_messages
      SET state = 'acked', lease_owner = NULL, lease_expires_at = NULL,
          updated_at = clock_timestamp()
      WHERE id = $1 AND lease_owner = $2::text::uuid
        AND state = 'leased' AND lease_expires_at > clock_timestamp()
      RETURNING #{returning()}
      """,
      [id, owner]
    )
  end

  def fail(repo, id, owner, error, max_attempts \\ 3, retry_base_ms \\ 1_000) do
    transition(
      repo,
      """
      UPDATE notifier_messages
      SET state = CASE WHEN attempts >= $3 THEN 'dead_letter' ELSE 'pending' END,
          failure_count = failure_count + 1,
          available_at = clock_timestamp() +
            LEAST($4::bigint * (1::bigint << LEAST(GREATEST(attempts - 1, 0), 20)), 30000) * interval '1 millisecond',
          lease_owner = NULL, lease_expires_at = NULL,
          last_error = $5, updated_at = clock_timestamp()
      WHERE id = $1 AND lease_owner = $2::text::uuid
        AND state = 'leased' AND lease_expires_at > clock_timestamp()
      RETURNING #{returning()}
      """,
      [id, owner, max_attempts, retry_base_ms, inspect(error, limit: 10) |> String.slice(0, 500)]
    )
  end

  def postpone(repo, id, owner, retry_base_ms \\ 1_000) do
    transition(
      repo,
      """
      UPDATE notifier_messages
      SET state = 'pending', attempts = attempts - 1,
          postponements = postponements + 1,
          available_at = clock_timestamp() +
            LEAST($3::bigint * (1::bigint << LEAST(postponements, 20)), 30000) * interval '1 millisecond',
          lease_owner = NULL, lease_expires_at = NULL,
          updated_at = clock_timestamp()
      WHERE id = $1 AND lease_owner = $2::text::uuid
        AND state = 'leased' AND lease_expires_at > clock_timestamp()
      RETURNING #{returning()}
      """,
      [id, owner, retry_base_ms]
    )
  end

  @doc "Expire rows past TTL, including stale leases, without touching a live lease."
  def expire(repo, outbound_ttl_ms \\ 300_000) do
    query(
      repo,
      """
      UPDATE notifier_messages
      SET state = 'expired', lease_owner = NULL, lease_expires_at = NULL,
          updated_at = clock_timestamp()
      WHERE state IN ('pending', 'leased')
        AND (expires_at <= clock_timestamp() OR
             (direction = 'outbound' AND
              inserted_at + $1::bigint * interval '1 millisecond' <= clock_timestamp()))
        AND (state = 'pending' OR lease_expires_at <= clock_timestamp())
      RETURNING #{returning()}
      """,
      [outbound_ttl_ms]
    )
    |> rows()
  end

  @doc "Reconcile expired leases in one guarded update. Call expire/1 first for TTL priority."
  def reconcile(repo, max_attempts \\ 3, retry_base_ms \\ 1_000, outbound_ttl_ms \\ 300_000) do
    query(
      repo,
      """
      UPDATE notifier_messages
      SET state = CASE WHEN attempts >= $1 THEN 'dead_letter' ELSE 'pending' END,
          failure_count = failure_count + 1,
          available_at = clock_timestamp() +
            LEAST($2::bigint * (1::bigint << LEAST(GREATEST(attempts - 1, 0), 20)), 30000) * interval '1 millisecond',
          lease_owner = NULL, lease_expires_at = NULL,
          last_error = 'lease_expired', updated_at = clock_timestamp()
      WHERE state = 'leased' AND lease_expires_at <= clock_timestamp()
        AND (expires_at IS NULL OR expires_at > clock_timestamp())
        AND (direction <> 'outbound' OR
             inserted_at + $3::bigint * interval '1 millisecond' > clock_timestamp())
      RETURNING #{returning()}
      """,
      [max_attempts, retry_base_ms, outbound_ttl_ms]
    )
    |> rows()
  end

  defp transition(repo, sql, params), do: repo |> query(sql, params) |> one()

  defp query(repo, sql, params), do: repo.query!(sql, params, timeout: @query_timeout)

  defp one(%{rows: []}), do: :none
  defp one(result), do: result |> rows() |> hd()

  defp rows(%{columns: columns, rows: rows}) do
    Enum.map(rows, fn values ->
      columns
      |> Enum.zip(values)
      |> Map.new(fn {column, value} -> {Map.fetch!(@column_atoms, column), value} end)
      |> decode_row()
    end)
  end

  defp decode_row(row) do
    type =
      case Message.decode_type(row.message_type) do
        {:ok, atom} -> atom
        :error -> {:unknown, row.message_type}
      end

    %{row | message_type: type, payload: JSON.decode!(row.payload)}
  end

  defp returning(alias_name \\ nil, opts \\ []) do
    prefix = if alias_name, do: alias_name <> ".", else: ""

    columns =
      Enum.map_join(@columns, ", ", fn
        "payload" -> "#{prefix}payload::text AS payload"
        "lease_owner" -> "#{prefix}lease_owner::text AS lease_owner"
        column -> "#{prefix}#{column}"
      end)

    if opts[:age] do
      columns <>
        ", (extract(epoch FROM clock_timestamp() - #{prefix}inserted_at) * 1000)::bigint AS age_ms"
    else
      columns
    end
  end
end
