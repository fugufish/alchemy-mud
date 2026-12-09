import Config

# Replaces the non-keyword lists in config/config.exs. Core tests boot
# without :alchemy_telnet. Dev and prod keep the default.
config :alchemy_runtime, :plugins, []

# Game features stay disabled in the test composition.
config :alchemy_runtime, :game_features_enabled, false
config :alchemy_runtime, :ruleset, :open_legend

config :alchemy_core, AlchemyCore.TcpListener,
  connection: [
    protocol_handlers: [],
    handlers: []
  ]
