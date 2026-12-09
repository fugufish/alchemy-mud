defmodule Alchemy.MixProject do
  use Mix.Project

  def project do
    [
      apps_path: "apps",
      version: "0.1.0",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      releases: releases()
    ]
  end

  defp releases do
    [
      alchemy: [
        applications: [
          alchemy_runtime: :permanent,
          alchemy_core: :permanent,
          alchemy_web: :load,
          alchemy_telnet: :load,
          alchemy_calendar: :load,
          alchemy_accounts: :load,
          alchemy_world: :load,
          inets: :load
        ]
      ],
      alchemy_plugin_fixture: [
        applications: [
          alchemy_runtime: :permanent,
          alchemy_core: :permanent,
          alchemy_fixture_plugin: :load
        ]
      ]
    ]
  end

  # Dependencies listed here are available only for this
  # project and cannot be accessed from applications inside
  # the apps folder.
  defp deps do
    []
  end
end
