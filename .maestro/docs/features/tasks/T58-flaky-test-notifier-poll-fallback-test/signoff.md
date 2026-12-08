# Sign-off: T58 Flaky test: notifier_poll_fallback_test "poller delivers while listener reconnect is suppressed"
**Feature:** T58 Flaky test: notifier_poll_fallback_test "poller delivers while listener reconnect is suppressed" (#58)
**Readiness:** Unverified

| Id | Scenario | Mode | User-facing | QA | User | Note |
|---|---|---|---|---|---|---|
| S1 | Poll fallback test controls or explicitly triggers poll timing so delivery outcome does not depend on alignment with a wall-clock tick or a 300 ms race window. | automated | n | Pass |  | S1/S2 verified from test at HEAD; S3 controller reports notifier tests 59 passed and full-suite notifier coverage passes; S4 controller reports --repeat-until-failure 50 passed (exit 0) and full suite 422 passed, 0 failed (exit 0). |
| S2 | With listener reconnect suppressed, the test observes no listener delivery and then observes the queued route delivered by the poller. | automated | n | Pass |  | S1/S2 verified from test at HEAD; S3 controller reports notifier tests 59 passed and full-suite notifier coverage passes; S4 controller reports --repeat-until-failure 50 passed (exit 0) and full suite 422 passed, 0 failed (exit 0). |
| S3 | Notifier changes preserve existing delivery, ordering, retry, expiry, dead-letter, listener, and worker behavior across notifier coverage. | automated | n | Pass |  | S1/S2 verified from test at HEAD; S3 controller reports notifier tests 59 passed and full-suite notifier coverage passes; S4 controller reports --repeat-until-failure 50 passed (exit 0) and full suite 422 passed, 0 failed (exit 0). |
| S4 | The fallback test is stable over at least 50 repetitions, and the repository's full test workflow passes. | automated | n | Pass |  | S1/S2 verified from test at HEAD; S3 controller reports notifier tests 59 passed and full-suite notifier coverage passes; S4 controller reports --repeat-until-failure 50 passed (exit 0) and full suite 422 passed, 0 failed (exit 0). |
