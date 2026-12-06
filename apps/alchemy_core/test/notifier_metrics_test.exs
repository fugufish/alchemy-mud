defmodule AlchemyCore.NotifierMetricsTest do
  use AlchemyCore.NotifierCase, async: false

  test "metrics count pending and leased depth and retained failure states" do
    pending = enqueue_inbound(unique_route())
    leased = enqueue_inbound(unique_route())
    failed = enqueue_inbound(unique_route())
    dead = enqueue_inbound(unique_route())

    Repo.query!(
      "UPDATE notifier_messages SET inserted_at = clock_timestamp() - interval '2 seconds' WHERE id = $1",
      [pending.id]
    )

    Repo.query!(
      "UPDATE notifier_messages SET state = 'leased', lease_expires_at = clock_timestamp() + interval '30 seconds' WHERE id = $1",
      [leased.id]
    )

    Repo.query!(
      "UPDATE notifier_messages SET state = 'pending', attempts = 2, failure_count = 2, inserted_at = clock_timestamp() - interval '2 seconds' WHERE id = $1",
      [failed.id]
    )

    Repo.query!(
      "UPDATE notifier_messages SET state = 'dead_letter', attempts = 3, failure_count = 3 WHERE id = $1",
      [dead.id]
    )

    assert {:ok, metrics} = AlchemyCore.Notifier.metrics(repo: Repo)
    assert metrics.queue_depth == 3
    assert metrics.attempt_count == 5
    assert metrics.failure_count == 5
    assert metrics.dead_letter_count == 1
    assert metrics.oldest_message_age_ms in 2_000..15_000
  end
end
