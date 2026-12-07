defmodule AlchemyCore.Notifier.Metrics do
  @moduledoc "Read-only snapshot of the selected notifier queue."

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
