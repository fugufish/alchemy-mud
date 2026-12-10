defmodule AlchemyRuntime do
  @moduledoc """
  Composition app for the Alchemy release.

  Runtime owns no game rules. It reads an explicit plugin list from config;
  `AlchemyCore.PluginSupervisor` loads those plugins at startup. Game
  features stay disabled until a composition includes a ruleset plugin.
  `:game_features_enabled` defaults to false and `:ruleset` defaults to
  `:open_legend` when the key is unset. Selection reads that same
  application env once during plugin-supervisor startup. After selection,
  the supervisor validates the configured `:content` list and publishes
  it before installing handlers or starting workers.
  """

  @default_ruleset :open_legend

  @doc """
  Returns the configured plugin list of OTP application atoms. A missing key
  means no plugins.
  """
  @spec plugins() :: [atom()]
  def plugins, do: Application.get_env(:alchemy_runtime, :plugins, [])

  @doc """
  Returns whether game features are enabled.

  Missing config, and any value other than `true`, is `false`.
  `AlchemyCore.RulesetSelection` reads the same key with the same default
  directly, because `alchemy_core` cannot depend on `alchemy_runtime`; keep
  the two in step.
  """
  @spec game_features_enabled?() :: boolean()
  def game_features_enabled? do
    Application.get_env(:alchemy_runtime, :game_features_enabled, false) == true
  end

  @doc """
  Returns the ruleset registration key selected at boot.

  Missing config is `:open_legend`. `AlchemyCore.RulesetSelection` reads the
  same key with the same default directly, because `alchemy_core` cannot
  depend on `alchemy_runtime`; keep the two in step.
  """
  @spec ruleset() :: atom()
  def ruleset, do: Application.get_env(:alchemy_runtime, :ruleset, @default_ruleset)

  @doc """
  Returns the content records configured for boot; a missing key means `[]`.

  An explicit `content: nil` is invalid and fails boot with `:invalid_record`.
  """
  @spec content() :: [Alchemy.Content.t()]
  def content, do: Application.get_env(:alchemy_runtime, :content, [])
end
