# Sign-off: T4 Postgres notifier-based queued message handling
**Feature:** T4 Postgres notifier-based queued message handling (#4)
**Readiness:** Unverified

| Id | Scenario | Mode | User-facing | QA | User | Note |
|---|---|---|---|---|---|---|
| S1 | Start a worker subscribed to a test route with a poll interval long enough to distinguish polling from wakeup. Enqueue a typed message while the worker is listening. Expected: it is claimed and delivered promptly through the notification wakeup, before the poll interval elapses. | automated | n | Pass |  |  |
| S2 | Start the queue worker with its notifier listener disconnected while its poller remains active. Enqueue a message and allow one poll interval to pass. Expected: the message is eventually claimed and delivered without a notification. | automated | n | Pass |  |  |
| S3 | Claim a message with worker A, simulate a crash before acknowledgement, and let the lease expire. Worker B then claims and delivers it. Expected: redelivery is at least once, while a consumer keyed by message ID handles the logical message only once. | automated | n | Pass |  |  |
| S4 | Enqueue messages 1..N on one route while several workers are active, and enqueue messages on a second route with a blocked receiver for the first route. Expected: the first route is observed strictly in sequence order with no concurrent claims for that route; the second route can progress concurrently. | automated | n | Pass |  |  |
| S5 | Make delivery fail repeatedly for a poison message until it exceeds the configured retry limit, then enqueue a later message on that route. Expected: the poison message enters dead-letter, the dead-letter/failure metric is emitted, and the documented terminal-message policy advances the route so the later message is not blocked forever. | automated | n | Pass |  |  |
| S6 | Make the configured Postgres endpoint unavailable and call the enqueue API. Expected: it returns an error or bounded backpressure result; it never reports enqueue success when no durable row was committed. | automated | n | Pass |  |  |
| S7 | Enqueue pending, failing, and dead-letter messages with controlled timestamps/states, then scrape the queue metrics endpoint or collector. Expected: oldest-message age, queue depth, failure count, and dead-letter count are present and reflect those records. | automated | n | Pass |  |  |
| S8 | Enqueue an outbound presentation message for a session that has closed, then advance/wait beyond the configured message TTL while workers and expiry processing run. Expected: the message reaches the terminal expired state and is not delivered to a replacement session. | automated | n | Pass |  |  |
