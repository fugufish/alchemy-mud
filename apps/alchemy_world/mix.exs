defmodule AlchemyWorld.MixProject do
  use Mix.Project

  def project do
    [
      app: :alchemy_world,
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
    [extra_applications: [:logger], env: [plugin_manifest: AlchemyWorld.Manifest]]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:alchemy_core, in_umbrella: true},
      {:alchemy_fixture_plugin, in_umbrella: true, only: :test, runtime: false}
    ]
  end
end
