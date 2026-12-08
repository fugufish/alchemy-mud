# QA Plan: Ship the telnet plugin in the alchemy release and enable it by default
**Status:** Approved
**Task:** T57 Ship the telnet plugin in the alchemy release and enable it by default (#57)
**PRD:** GitHub issue #57@36b24ff9b62ab7881c65241564510cd6ef5d3683

## Scope

Verify the release composition, default runtime plugin configuration and listener handler wiring, test-environment isolation, and operator documentation for `:alchemy_telnet` and `:telnet_baseline`. The handler supports BINARY (0), SUPPRESS-GO-AHEAD (3), and TIMING-MARK (6); its default policy does not make unsolicited offers. A real connection test should explicitly configure an offer if it intends to observe a server-initiated offer, or send `DO 3` and `DO 0` and assert the handler's standard responses.

## Scenarios

| Id | Scenario | Source | Mode | User-facing | Test |
|---|---|---|---|---|---|
| S1 | Build or inspect the default `alchemy` release composition and verify `:alchemy_telnet` is included with a start mode that makes it available to the runtime plugin loader. | AC1 | automated | n | `apps/alchemy_core/test/release_applications_test.exs` — `alchemy release includes alchemy_telnet and keeps core/runtime permanent` |
| S2 | Boot the listener with the default config, connect over TCP using the assigned `MUD_PORT`, and verify the baseline handler is loaded and its configured `offer:` policy produces the expected SGA and BINARY negotiation bytes; also verify handler `notify:` events if enabled by the test fixture. | AC1 | automated | n | `apps/alchemy_telnet/test/telnet_default_boot_test.exs` — `default listener loads telnet_baseline and negotiates configured offers` |
| S3 | Run core tests under `MIX_ENV=test` with test configuration excluding `:alchemy_telnet`; verify core starts and runs without resolving or requiring the plugin. | AC2 | automated | n | `apps/alchemy_core/test/plugin_test_config_test.exs` — `test config keeps core plugin list independent of alchemy_telnet` |
| S4 | Check the README Telnet section states that the plugin is enabled by default and documents the configuration change needed to disable it; ensure its instructions match the configured plugin and handler keys. | AC3 | automated | n | `apps/alchemy_core/test/readme_telnet_defaults_test.exs` — `documents default enablement and opt-out` |

### Seed data and fixtures

No database seed data is needed. S2 should use an isolated test peer/listener fixture modeled on `AlchemyTelnet.TestPeer.with_live_peer/3` and a plain TCP client. Assert actual Telnet bytes: `IAC WILL 3` for a client `DO 3`, and the policy-specific expected BINARY response/offer. Keep notifications in-process through a test-owned `notify: self()` option when observing registration and negotiation.

### Accounts

None. All scenarios run in the test environment without user accounts.

### Flags and config

Use the default `:alchemy` release configuration for S1/S2. For S2, assert plugin list includes `:alchemy_telnet` and the TcpListener's connection config includes `:telnet_baseline` under `protocol_handlers:` plus the expected direct handler options under `handlers:` so `offer:` and `notify:` take effect. Use `MIX_ENV=test` for S3 and verify the test plugin list does not require `:alchemy_telnet`; avoid changing global application env in a way that leaks between tests. S4 checks the documented disable path against the actual config mechanism.

### Services

S1 and S3 require no running service beyond Mix/OTP. S2 uses a local TCP listener bound to `MUD_PORT`, read from the environment or `.env.worktree`; never hard-code a port. S4 is a source-content check and needs no service. Acquire a dynamically assigned port through `maestro ports mud` if `MUD_PORT` is not available.

### Stubs and reset

Use the test peer to isolate the listener in a separate BEAM node where practical, and close the TCP socket/listener in `on_exit` or the fixture cleanup. Restore any application environment values changed by a test. The release test may write `_build/prod`; do not use production data or a live database.

### Setup command

`mix deps.get`

## Risk areas

- Test environment accidentally inherits the default plugin list and makes core tests depend on `:alchemy_telnet`; explicitly verify test configuration isolation.
- `:telnet_baseline` must be present in both the listener's protocol-handler resolution path and direct `handlers:` options when `offer:`/`notify:` are expected; omitting or duplicating ownership can make options ineffective or trigger validation errors.
- Release application-list drift can leave a configured plugin unavailable in the packaged release; inspect built release composition, not only root Mix configuration.
- The baseline plugin's default offer list is empty. A connection test that expects unsolicited SGA/BINARY offers without configuring `offer:` would test the wrong policy; distinguish initial offers from replies to peer `DO` requests.
- Live TCP tests must use `MUD_PORT` from the worktree environment or `.env.worktree`; never hard-code a port, and ensure the socket is closed even on assertion failure.
- README wording can become stale if the opt-out instructions do not remove the plugin from runtime config and its protocol handler wiring consistently.
