# Shared configuration for every application in the umbrella.
#
# Database connection settings live in config/runtime.exs and are read from
# the process environment; DB_PORT has no default.
import Config

config :alchemy_core, ecto_repos: [Alchemy.Repo]

config :alchemy_runtime, :plugins, []
