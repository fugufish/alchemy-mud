import Config

# Replaces the non-keyword lists in config/config.exs. Core tests boot
# without :alchemy_telnet. Dev and prod keep the default.
config :alchemy_runtime, :plugins, []

config :alchemy_core, AlchemyCore.TcpListener,
  connection: [
    protocol_handlers: [],
    handlers: []
  ]
