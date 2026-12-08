# Alchemy MSSP

MSSP (MUD Server Status Protocol, Telnet option 70) plugin for Alchemy.

This app is an Alchemy plugin (`id: :mssp`) that registers one
`:protocol_handlers` entry with key `:mssp`, owned by `:mssp`, implemented by
`AlchemyMssp.Handler`.

## Enable

The plugin is off by default. To enable it, add the app to the runtime plugin
list and add the handler key to the connection's protocol handlers:

```elixir
config :alchemy_runtime, :plugins, [:alchemy_mssp, :alchemy_telnet]

config :alchemy_core, AlchemyCore.TcpListener,
  connection: [protocol_handlers: [:mssp, :telnet_baseline]]
```

The manifest also declares `AlchemyMssp.StartTime` as a child so the server
start time is recorded when the plugin boots.

## Wire exchange

On connection start, the handler offers MSSP with `IAC WILL 70`.

When the client's `IAC DO 70` turns the option on, the handler sends exactly one
`IAC SB 70 ... IAC SE` subnegotiation containing `NAME`, `PLAYERS`, `UPTIME`,
and any configured optional variables. The values are computed when that
subnegotiation is built. MSSP then stays on; the handler does not send
`IAC WONT 70` after the reply.

While the option is already on, a repeated `DO 70` is a no-op (RFC 1143 Q-method
suppression; core does not call the handler again). A client that wants fresh
data must start a new connection, or turn MSSP off and on again by sending
`IAC DONT 70` and then `IAC DO 70`. The re-enable produces a fresh
subnegotiation.

If the client answers `DONT 70` to the initial offer, or never answers before
negotiation times out, no MSSP subnegotiation is sent and the option stays off.

## Configuration

Settings are read each time a subnegotiation is built. Handler init options take
precedence over application env for `:alchemy_mssp`; if neither is set, the
default is used.

In a normal boot that precedence does not come into play. `AlchemyCore.TcpListener`
resolves a registered handler as `{module, registration.metadata}`, and this
plugin's registration has `metadata: []`, so `AlchemyMssp.Handler.init/1`
receives no options and only the application env has any effect. Handler options
apply only through a direct `handlers:` entry, which overlays the `:mssp`
registration; repeat the Telnet handler map when you set `handlers:`.

| Setting | Handler opt | App env | Default |
|---|---|---|---|
| Server name | `:name` | `:alchemy_mssp, :name` | `"Alchemy"` |
| Optional variables | `:variables` | `:alchemy_mssp, :variables` | `[]` |
| Status source | `:status` | `:alchemy_mssp, :status` | `{AlchemyMssp.Status.Default, []}` |

Example:

```elixir
config :alchemy_mssp,
  name: "My MUD",
  variables: [
    {"CODEBASE", "Alchemy"},
    {"CONTACT", "admin@example.com"},
    {"AREAS", ["east", "west"]},
    {"CRAWL DELAY", 4}
  ],
  status: {MyApp.MsspStatus, []}
```

### Variables

`:variables` is an ordered list of `{name, value}` entries. The required
variables `NAME`, `PLAYERS`, and `UPTIME` are always sent first, in that order,
and each appears exactly once. Configured entries named `NAME`, `PLAYERS`, or
`UPTIME` are reserved; they are dropped with a warning.

Supported value shapes are:

- a binary string, sent as one `MSSP_VAL`;
- an integer, sent as its decimal string in one `MSSP_VAL`;
- a non-empty list of binary strings and/or integers, sent as one `MSSP_VAL` per
  element in list order.

For example, `{"AREAS", ["east", "west"]}` is encoded as one `MSSP_VAR` for
`AREAS` followed by two `MSSP_VAL` values, `east` and `west`.

Entries that are not `{name, value}` pairs, or whose value is an improper list,
are dropped with a warning. A value that is not a supported shape is dropped.
Note that a charlist is a list of integers, so a charlist value is encoded as
multiple decimal `MSSP_VAL` values (one per integer), not as a single string.

### Sanitisation

MSSP uses bytes `1` (`MSSP_VAR`) and `2` (`MSSP_VAL`) as framing separators and
cannot represent `NUL` (`0`). If a variable name or any of its values contains
byte `0`, `1`, or `2`, or if a name is empty, a list value is empty, or a value
is not a supported type, that whole variable is dropped from the payload and a
warning is logged (without the raw value). A partially bad list value is dropped
as a whole; no partial list is sent.

If the configured `NAME` is invalid, the handler falls back to the default name
`"Alchemy"`.

Byte `255` (`IAC`) is not dropped. Core escapes `IAC` bytes inside the
subnegotiation payload before sending it.

## Status source

`PLAYERS` and `UPTIME` come from an `AlchemyMssp.Status` source. The source is a
`{module, arg}` pair resolved in this order:

1. handler init option `:status`;
2. `Application.get_env(:alchemy_mssp, :status)`;
3. `{AlchemyMssp.Status.Default, []}`.

The behaviour is:

```elixir
defmodule AlchemyMssp.Status do
  @callback players(arg :: term()) :: non_neg_integer()
  @callback uptime(arg :: term()) :: non_neg_integer()
end
```

`players/1` returns the value reported as `PLAYERS`. `uptime/1` returns the
server start time in Unix seconds, as reported by MSSP `UPTIME`.

The default source (`AlchemyMssp.Status.Default`) reports `PLAYERS` as the number
of active children under `AlchemyCore.ConnectionSupervisor`. This is a
user-approved stand-in until logins exist. It counts open connections, including
crawlers and connections that have not logged in. Replace it by implementing
`AlchemyMssp.Status` and configuring a source:

Implementation in application code:

```elixir
defmodule MyApp.MsspStatus do
  @behaviour AlchemyMssp.Status

  @impl true
  def players(_arg), do: MyApp.PlayerRegistry.online_count()

  @impl true
  def uptime(_arg), do: MyApp.Runtime.started_at_unix()
end
```

Then select it in configuration, for example in `config/runtime.exs` (or
`config/config.exs`):

```elixir
config :alchemy_mssp, :status, {MyApp.MsspStatus, []}
```

The source is called when a subnegotiation is built. If a source call raises or
exits, or returns a value that is not a non-negative integer, the handler logs a
warning and uses the default source for that field so a broken source does not
crash a connection.

## Uptime

`UPTIME` is the server start time (Unix seconds). `AlchemyMssp.StartTime` is a
manifest child started by the plugin supervisor; it records
`System.os_time(:second)` in `:persistent_term` on boot and returns `:ignore`.
`AlchemyMssp.Status.Default.uptime/1` returns that recorded time, falling back to
the VM start time when no recorded value is present (for example, in tests that
drive the handler without booting the plugin).

Known limitation: because the start time is recorded when the plugin child
starts, restarting `PluginSupervisor` alone moves the recorded start time
forward even if the VM and listener did not restart. For MSSP's "server started
at" meaning this is acceptable; the VM-start fallback can also be stale across
in-VM restarts when the plugin was not booted.
