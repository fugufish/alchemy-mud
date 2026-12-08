defmodule AlchemyFixturePlugin.Manifest do
  @moduledoc """
  Test fixture plugin used to exercise plugin migrations and contract
  version 2.

  This application is not part of the `alchemy` release. Its manifest
  declares `contract_version` equal to `Alchemy.Plugin.contract_version/0`,
  which is 2. Version 1 is no longer accepted.

  It registers one `:entity_types` entry and the `:components` entry that
  entry names:

    * `:entity_types` key `{:fixture_plugin, :fixture}`, module
      `AlchemyFixturePlugin.Entity`. Metadata is `container: false`,
      `components: [:health]`, `persistence: :durable`, and
      `restart: {3, 5}`. `:persistence` is required and is `:durable` or
      `:transient`. `:container` defaults to `false`, `:components` to `[]`,
      and `:restart` to `{3, 5}` when a manifest omits them. Only those four
      metadata keys are admitted.
    * `:components` key `:health`, module `AlchemyFixturePlugin.Health`.
      `key/0` returns `:health`, `schema_version/0` returns `1`, and
      `persistence/0` returns `:durable`. The module exports `key/0`,
      `schema_version/0`, `persistence/0`, `cast/1`, and `upgrade/2`.
  """

  @behaviour Alchemy.Plugin

  @impl true
  def manifest do
    %Alchemy.Plugin.Manifest{
      id: :fixture_plugin,
      version: "1.0.0",
      contract_version: Alchemy.Plugin.contract_version(),
      registrations: [
        %Alchemy.Plugin.Registration{
          type: :entity_types,
          key: {:fixture_plugin, :fixture},
          owner: :fixture_plugin,
          module: AlchemyFixturePlugin.Entity,
          contract_version: Alchemy.Plugin.contract_version(),
          metadata: %{
            container: false,
            components: [:health],
            persistence: :durable,
            restart: {3, 5}
          }
        },
        %Alchemy.Plugin.Registration{
          type: :components,
          key: :health,
          owner: :fixture_plugin,
          module: AlchemyFixturePlugin.Health,
          contract_version: Alchemy.Plugin.contract_version(),
          metadata: %{}
        }
      ]
    }
  end
end
