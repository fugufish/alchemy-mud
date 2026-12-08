defmodule AlchemyCore.PluginRegistriesTest do
  use ExUnit.Case

  alias AlchemyCore.{TestFixtures, TestPluginStartup}

  @keys [
    protocol_handlers: :protocol,
    entity_types: {:all_types, :entity},
    components: :all_types,
    commands: :command,
    rulesets: :ruleset,
    event_handlers: :event,
    scheduled_systems: :scheduled
  ]

  test "S6 every registry type returns the configured owner and module" do
    TestFixtures.load([:all_types])

    assert {:ok, snapshot} =
             apply(AlchemyCore.PluginLoader, :load, [[TestFixtures.app(:all_types)]])

    assert length(snapshot.registrations) == 7

    TestPluginStartup.with_peer([:all_types], fn peer, result, listener ->
      assert {:ok, _} = result
      assert is_pid(listener)

      for {type, key} <- @keys do
        assert {:ok, registration} =
                 :peer.call(peer, AlchemyCore.PluginRegistry, :fetch, [type, key])

        assert registration.owner == :all_types
        assert registration.module == TestFixtures.module(:all_types)

        if type == :commands, do: assert(registration.metadata.aliases == [:shortcut])

        if type == :entity_types do
          assert registration.metadata.persistence == :durable
          assert registration.metadata.components == [:all_types]
        end

        if type == :event_handlers do
          assert registration.metadata.subscriptions == [:fixture_event]
          assert registration.metadata.filter == :all
          assert registration.metadata.mode == :async
        end
      end
    end)
  end

  test "an explicitly selected missing registry table returns not-found" do
    assert :error =
             apply(AlchemyCore.PluginRegistry, :fetch, [
               :commands,
               :missing,
               :alchemy_fixture_missing_registry_table
             ])
  end
end
