defmodule AlchemyWeb.MixProject do
  use Mix.Project

  def project do
    [
      app: :alchemy_web,
      version: "0.1.0",
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  def application do
    [
      extra_applications: [:logger],
      env: [plugin_manifest: AlchemyWeb.Manifest]
    ]
  end

  defp deps do
    [
      {:alchemy_core, in_umbrella: true},
      {:phoenix, "~> 1.8"},
      {:bandit, "~> 1.15"},
      {:jason, "~> 1.4"}
    ]
  end
end
