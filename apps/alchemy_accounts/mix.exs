defmodule AlchemyAccounts.MixProject do
  use Mix.Project

  def project do
    [
      app: :alchemy_accounts,
      version: "0.1.0",
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps()
    ]
  end

  def application do
    [
      extra_applications: [:logger, :crypto],
      env: [plugin_manifest: AlchemyAccounts.Manifest]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:alchemy_core, in_umbrella: true},
      {:ecto_sql, "~> 3.15"},
      {:argon2_elixir, "~> 5.0"},
      {:telemetry, "~> 1.3"}
    ]
  end
end
