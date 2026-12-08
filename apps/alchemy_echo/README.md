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

For a password or login prompt, the session returns `AlchemyEcho.suppress()`
ahead of the prompt to stop client local echo, then returns
`AlchemyEcho.restore()` with its next messages once the secret line is read
to resume it. Session callbacks run inside the connection process, so they
use these message forms; `AlchemyEcho.suppress/1` and `AlchemyEcho.restore/1`
take a connection pid and are for code outside the connection (called from
inside it they return `{:error, :in_connection}`). Each affects only its own
connection.

```elixir
def init(_context, _opts),
  do: {:ok, :awaiting_password, [AlchemyEcho.suppress(), {:prompt, "Password: "}]}

def handle_frame({:line, _secret}, :awaiting_password),
  do: {:ok, :ready, [AlchemyEcho.restore(), {:text, "Welcome.\r\n"}]}
```

## Return values and negotiation

`suppress/0` and `restore/0` only build the message tuples
`{:request_option, :will, 1}` and `{:request_option, :wont, 1}`. The
connection sends `IAC WILL ECHO` or `IAC WONT ECHO` when it processes them,
in order with the session's other messages, so `IAC WILL ECHO` reaches the
client before the prompt. `suppress/1` and `restore/1` ask the connection
directly from another process.

`suppress/1` and `restore/1` return the
`AlchemyCore.Connection.request_option/3` result unchanged:

- `:ok` — the owning handler was called and its negotiation output was
  applied. `:ok` does not mean the peer agreed.
- `{:error, :invalid_request}` — bad verb or option (no handler called).
- `{:error, :unowned_option}` — no handler owns the option.
- `{:error, :slow_client}` — the output queue overflowed; the connection is
  closed.
- `{:error, :closed}` — the connection is gone or already closing.
- `{:error, :in_connection}` — called from the connection process itself,
  such as a session callback; use `suppress/0` or `restore/0` there.

After a restore, negotiation stays pending at `:wantno` until the client
confirms with `DONT ECHO`; a re-suppress requested while restore is pending is
queued and sent after that confirmation.

## Close and state

ECHO state is per connection and lives only in that connection's process. If
the connection closes mid-password, the state disappears with the connection
and no input is logged by this plugin. A new connection starts with ECHO off
unless the handler is configured with `offer: [{:will, 1}]`.
