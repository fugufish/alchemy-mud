defmodule AlchemyCore.Notifier.Metrics do
  @moduledoc """
  Read-only snapshot of the selected notifier queue.

  `collect(repo)` queries the whole queue in `repo` and returns
  `{:ok, snapshot}` or `{:error, :database_unavailable}`. The snapshot contains
  `queue_depth` (pending and leased rows, including delayed pending rows),
  `oldest_message_age_ms` (age of the oldest such row, or zero when empty),
  `attempt_count` and `failure_count` (persisted sums across retained rows),
  and `dead_letter_count` (rows currently dead-lettered). PostgreSQL time is
  used for age. A successful collection emits
  `[:alchemy, :notifier, :metrics]` with the snapshot as measurements and empty
  metadata; a failed query emits no snapshot event. Terminal rows remain
  included in attempt/failure sums, while acked, expired and dead-letter rows
  are excluded from depth and age.
  """

  @event [:alchemy, :notifier, :metrics]

  def collect(repo) do
    try do
      %{rows: [[depth, age_ms, attempts, failures, dead_letters]]} =
        repo.query!(
          """
          SELECT
            count(*) FILTER (WHERE state IN ('pending', 'leased')),
            coalesce(greatest(0, (extract(epoch FROM
              (clock_timestamp() - min(inserted_at) FILTER
                (WHERE state IN ('pending', 'leased')))) * 1000)::bigint), 0),
            coalesce(sum(attempts), 0),
            coalesce(sum(failure_count), 0),
            count(*) FILTER (WHERE state = 'dead_letter')
          FROM notifier_messages
          """,
          [],
          timeout: 2_000
        )

      snapshot = %{
        queue_depth: depth,
        oldest_message_age_ms: age_ms,
        attempt_count: attempts,
        failure_count: failures,
        dead_letter_count: dead_letters
      }

      :telemetry.execute(@event, snapshot, %{})
      {:ok, snapshot}
    rescue
      _ -> {:error, :database_unavailable}
    end
  end
end
