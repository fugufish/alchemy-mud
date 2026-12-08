# Sign-off: T57 Ship the telnet plugin in the alchemy release and enable it by default
**Feature:** T57 Ship the telnet plugin in the alchemy release and enable it by default (#57)
**Readiness:** Unverified

| Id | Scenario | Mode | User-facing | QA | User | Note |
|---|---|---|---|---|---|---|
| S1 | Build or inspect the default `alchemy` release composition and verify `:alchemy_telnet` is included with a start mode that makes it available to the runtime plugin loader. | automated | n | Pass |  |  |
| S2 | Boot the listener with the default config, connect over TCP using the assigned `MUD_PORT`, and verify the baseline handler is loaded and its configured `offer:` policy produces the expected SGA and BINARY negotiation bytes; also verify handler `notify:` events if enabled by the test fixture. | automated | n | Pass |  |  |
| S3 | Run core tests under `MIX_ENV=test` with test configuration excluding `:alchemy_telnet`; verify core starts and runs without resolving or requiring the plugin. | automated | n | Pass |  |  |
| S4 | Check the README Telnet section states that the plugin is enabled by default and documents the configuration change needed to disable it; ensure its instructions match the configured plugin and handler keys. | automated | n | Pass |  |  |
