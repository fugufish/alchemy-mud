defmodule AlchemyCore.MixProject do
  use Mix.Project

  def project do
    [
      app: :alchemy_core,
      version: "0.1.0",
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      elixir: "~> 1.20",
      elixirc_paths: elixirc_paths(Mix.env()),
      test_ignore_filters: [&String.starts_with?(&1, "test/fixtures/migrations/")],
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  def application do
    [
      extra_applications: [:logger],
      mod: {AlchemyCore.Application, []}
    ]
  end

  defp deps do
    [
      {:ecto_sql, "~> 3.15"},
      {:postgrex, "~> 0.23"},
      {:jason, "~> 1.4"},
      {:telemetry, "~> 1.3"},
      {:thousand_island, "~> 1.4"}
    ]
  end
end
