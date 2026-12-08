# AlchemyEcho

Telnet ECHO (option 1, RFC 857) as an Alchemy protocol plugin. It lets server
code ask a client to stop local echo for sensitive input such as a password,
then restore it. The plugin negotiates ECHO only; it does not echo characters.

## Configuration

`AlchemyEcho` is opt-in. Add the OTP app to the runtime plugin list and enable
its protocol-handler registration key (`:echo`, plugin id `:echo`, option 1)
in the connection handler list:

```elixir
config :alchemy_runtime, :plugins, [:alchemy_telnet, :alchemy_echo]

config :alchemy_core, AlchemyCore.TcpListener,
  connection: [protocol_handlers: [:telnet_baseline, :echo]]
```

`AlchemyTelnet` provides the RFC 1143 helper this plugin uses. The `:echo`
handler owns option 1 only and can be listed in either order with
`:telnet_baseline`.

## Password/login flow

For a password or login prompt, call `AlchemyEcho.suppress/1` before sending
the prompt to stop client local echo, then call `AlchemyEcho.restore/1` after
the secret line is read to resume it. Both take one connection pid and affect
only that connection.

## Return values and negotiation

`suppress/1` sends `IAC WILL ECHO` (`request_option(conn, :will, 1)`) and
`restore/1` sends `IAC WONT ECHO` (`request_option(conn, :wont, 1)`). Both
return the `AlchemyCore.Connection.request_option/3` result unchanged:

- `:ok` — the owning handler was called and its negotiation output was
  applied. `:ok` does not mean the peer agreed.
- `{:error, :invalid_request}` — bad verb or option (no handler called).
- `{:error, :unowned_option}` — no handler owns the option.
- `{:error, :slow_client}` — the output queue overflowed; the connection is
  closed.
- `{:error, :closed}` — the connection is gone or already closing.

After `restore/1`, negotiation stays pending at `:wantno` until the client
confirms with `DONT ECHO`; a re-suppress requested while restore is pending is
queued and sent after that confirmation.

## Close and state

ECHO state is per connection and lives only in that connection's process. If
the connection closes mid-password, the state disappears with the connection
and no input is logged by this plugin. A new connection starts with ECHO off
unless the handler is configured with `offer: [{:will, 1}]`.
