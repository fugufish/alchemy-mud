# Shared configuration for every application in the umbrella.
#
# Database connection settings live in config/runtime.exs and are read from
# the process environment; DB_PORT has no default.
import Config

config :alchemy_core, ecto_repos: [Alchemy.Repo]

config :alchemy_runtime, :plugins, []

config :alchemy_core, AlchemyCore.TickScheduler, interval_ms: 100

config :alchemy_core, AlchemyCore.TcpListener,
  transport: AlchemyCore.Transport.ThousandIsland,
  # Bound stalled writes to 5 s while normal final output can still drain.
  transport_options: [send_timeout: 5_000],
  connection: [
    protocol_handlers: [],
    handlers: [],
    session: AlchemyCore.Session.Noop,
    max_frame_bytes: 4_096,
    oversize_policy: :truncate,
    max_output_queue_bytes: 262_144,
    idle_timeout_ms: 1_800_000,
    negotiation_timeout_ms: 5_000
  ]
