# Shared configuration for every application in the umbrella.
#
# Database connection settings live in config/runtime.exs and are read from
# the process environment; DB_PORT has no default.
import Config

config :alchemy_core, ecto_repos: [Alchemy.Repo]

config :alchemy_runtime, :plugins, [:alchemy_telnet]

# Off until a composition includes a ruleset plugin. Selection reads these
# once at plugin-supervisor startup; an unset key still defaults to :open_legend.
config :alchemy_runtime, :game_features_enabled, false
config :alchemy_runtime, :ruleset, :open_legend

config :alchemy_core, AlchemyCore.TickScheduler, interval_ms: 100

config :alchemy_core, AlchemyCore.Entity.Server, flush_interval_ms: 5_000

config :alchemy_core, AlchemyCore.Entity.Loader, load_cap: 8

config :alchemy_core, AlchemyCore.Entity.BootLoader, world_id: nil

config :alchemy_core, AlchemyCore.TcpListener,
  transport: AlchemyCore.Transport.ThousandIsland,
  # Bound stalled writes to 5 s while normal final output can still drain.
  transport_options: [send_timeout: 5_000],
  connection: [
    protocol_handlers: [:telnet_baseline],
    # Config deep-merges keyword lists, and {Module, opts} is a keyword
    # entry, so handlers: [] in config/test.exs would not remove it.
    handlers: [
      %{module: AlchemyTelnet.Handler, offer: [{:will, 3}, {:will, 0}]}
    ],
    session: AlchemyCore.Session.Noop,
    max_frame_bytes: 4_096,
    oversize_policy: :truncate,
    max_output_queue_bytes: 262_144,
    idle_timeout_ms: 1_800_000,
    negotiation_timeout_ms: 5_000
  ]

env_config = Path.expand("#{config_env()}.exs", __DIR__)

if File.exists?(env_config) do
  import_config(env_config)
end
