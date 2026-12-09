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

defmodule AlchemyCore.CommandRegistriesTest do
  use ExUnit.Case
  alias AlchemyCore.TestFixtures, as: F
  @table AlchemyCore.CommandVerbTable

  test "S1 macro registration records explicit verbs and syntax" do
    [{module, _}] =
      Code.compile_string("""
      defmodule AlchemyCore.TestLookCommand do
        use Alchemy.Command, name: :look, verbs: ["look", "l"], syntax: "[target]"
        def run(_args, _context), do: :ok
      end
      """)

    [registration] = apply(Alchemy.Command, :registrations, [:cmd_a, [module]])
    assert registration.type == :commands
    assert registration.key == {:cmd_a, :look}
    assert registration.owner == :cmd_a
    assert registration.module == module
    assert registration.contract_version == Alchemy.Plugin.contract_version()

    assert registration.metadata == %{
             verbs: ["look", "l"],
             syntax: "[target]",
             overrides: nil,
             variant: false
           }

    assert {:ok, table} =
             apply(@table, :build, [[%{registration: registration, requires: []}], %{}])

    assert apply(@table, :lookup, [table, "look"]) == registration
    assert apply(@table, :lookup, [table, "l"]) == registration
    assert apply(@table, :lookup, [table, "lo"]) == :error
  end

  test "S1 direct command registration is available through registry verb lookup after boot" do
    F.load([:cmd_a])

    AlchemyCore.TestPluginStartup.with_peer([:cmd_a], fn peer, result, listener ->
      assert {:ok, _} = result
      assert is_pid(listener)

      assert {:ok, registration} =
               :peer.call(peer, AlchemyCore.PluginRegistry, :fetch, [:commands, {:cmd_a, :look}])

      assert :peer.call(peer, AlchemyCore.PluginRegistry, :fetch_verb, ["look"]) == registration
      assert :peer.call(peer, AlchemyCore.PluginRegistry, :fetch_verb, ["lo"]) == :error
      commands = :peer.call(peer, AlchemyCore.PluginRegistry, :all, [:commands])
      refute Enum.any?(commands, fn row -> match?({:__verb__, _}, row.key) end)
      assert :peer.call(peer, AlchemyCore.PluginRegistry, :all, [:__verb__]) == []
    end)
  end

  test "S4 direct dependency authorizes a command override" do
    a = F.command_descriptor(:a, :look, ["look"])
    b = F.command_descriptor(:b, :inspect, ["look"], requires: [:a], overrides: {:a, :look})
    assert {:ok, table} = apply(@table, :build, [[a, b], %{}])
    assert apply(@table, :lookup, [table, "look"]) == b.registration
  end

  test "S5 runtime override selects a claiming command" do
    a = F.command_descriptor(:a, :look, ["look"])
    b = F.command_descriptor(:b, :inspect, ["look"])
    assert {:ok, table} = apply(@table, :build, [[a, b], %{"look" => {:b, :inspect}}])
    assert apply(@table, :lookup, [table, "look"]) == b.registration
  end

  test "S5 malformed runtime override config is rejected" do
    a = F.command_descriptor(:a, :look, ["look"])

    assert {:error, %{reason: {:invalid_command_override, _}, key: nil}} =
             apply(@table, :build, [[a], %{:look => :bad}])

    assert {:error, %{reason: {:invalid_command_override, _}, key: "look"}} =
             apply(@table, :build, [[a], %{"look" => :bad}])

    assert {:error, %{reason: {:invalid_command_override, _}, key: nil}} =
             apply(@table, :build, [[a], :not_a_map])
  end

  test "S5 runtime override target must claim the verb" do
    a = F.command_descriptor(:a, :other, ["other"])
    b = F.command_descriptor(:b, :inspect, ["look"])

    assert {:error, %{reason: {:invalid_command_override, _}}} =
             apply(@table, :build, [[a, b], %{"look" => {:a, :other}}])
  end

  test "S5 missing runtime override target is rejected" do
    b = F.command_descriptor(:b, :inspect, ["look"])

    assert {:error, %{reason: {:invalid_command_override, _}}} =
             apply(@table, :build, [[b], %{"look" => {:a, :other}}])
  end

  test "S5 runtime choice contradicting valid command override is rejected" do
    a = F.command_descriptor(:a, :look, ["look"])
    b = F.command_descriptor(:b, :inspect, ["look"], requires: [:a], overrides: {:a, :look})

    assert {:error, %{reason: {:command_override_conflict, "look", _}}} =
             apply(@table, :build, [[a, b], %{"look" => {:a, :look}}])
  end
end
