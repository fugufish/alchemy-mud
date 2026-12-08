defmodule AlchemyMlsp.MixProject do
  use Mix.Project

  def project do
    [
      app: :alchemy_mlsp,
      version: "0.1.0",
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      elixir: "~> 1.20",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: [
        {:alchemy_core, in_umbrella: true},
        {:alchemy_mtts, in_umbrella: true, only: :test, runtime: false}
      ]
    ]
  end

  def application do
    [extra_applications: [:logger], env: [plugin_manifest: AlchemyMlsp.Manifest]]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]
end
