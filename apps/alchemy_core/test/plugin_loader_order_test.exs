defmodule AlchemyCore.PluginLoaderOrderTest do
  use ExUnit.Case

  alias AlchemyCore.{TestFixtures, TestPluginStartup}

  test "S1 orders a dependency before its dependent in either configured order" do
    TestFixtures.load([:a, :b])

    for order <- [[:b, :a], [:a, :b]] do
      apps = Enum.map(order, &TestFixtures.app/1)
      assert {:ok, snapshot} = apply(AlchemyCore.PluginLoader, :load, [apps])
      assert snapshot.ids == [:a, :b]
      assert Enum.map(snapshot.registrations, & &1.owner) == [:a, :b]

      TestPluginStartup.with_peer(order, fn peer, result, listener ->
        assert {:ok, _} = result
        assert is_pid(listener)

        for id <- [:a, :b] do
          assert {:ok, %{owner: ^id}} =
                   :peer.call(peer, :erlang, :apply, [
                     AlchemyCore.PluginRegistry,
                     :fetch,
                     [:commands, id]
                   ])
        end
      end)
    end
  end

  test "variant plugins boot in dependency order" do
    TestPluginStartup.with_peer([:variant_b, :variant_a], fn peer, result, listener ->
      assert {:ok, _} = result
      assert is_pid(listener)

      assert {:ok, first} =
               :peer.call(peer, AlchemyCore.PluginRegistry, :fetch, [
                 :commands,
                 {:variant_a, :look}
               ])

      assert {:ok, second} =
               :peer.call(peer, AlchemyCore.PluginRegistry, :fetch, [
                 :commands,
                 {:variant_b, :inspect}
               ])

      assert :peer.call(peer, AlchemyCore.PluginRegistry, :fetch_verb, ["look"]) == [
               first,
               second
             ]
    end)
  end
end

defmodule AlchemyCore.CommandVerbOrderTest do
  use ExUnit.Case
  alias AlchemyCore.TestFixtures, as: F
  @table AlchemyCore.CommandVerbTable

  test "S3 manifest order cannot settle a shared verb" do
    a = F.command_descriptor(:a, :look, ["look"])
    b = F.command_descriptor(:b, :inspect, ["look"])

    for descriptors <- [[a, b], [b, a]] do
      assert {:error, %{reason: {:verb_conflict, "look", claimants}}} =
               apply(@table, :build, [descriptors, %{}])

      assert MapSet.new(Enum.map(claimants, & &1.key)) ==
               MapSet.new([{:a, :look}, {:b, :inspect}])
    end
  end

  describe "S7 variants" do
    test "two variant claimants retain dependency order" do
      a = F.command_descriptor(:a, :look, ["look"], variant: true)
      b = F.command_descriptor(:b, :inspect, ["look"], variant: true, requires: [:a])
      assert {:ok, table} = apply(@table, :build, [[a, b], %{}])
      assert apply(@table, :lookup, [table, "look"]) == [a.registration, b.registration]
    end

    test "runtime override of an all-variant verb is a command_override_conflict" do
      a = F.command_descriptor(:a, :look, ["look"], variant: true)
      b = F.command_descriptor(:b, :inspect, ["look"], variant: true, requires: [:a])

      assert {:error, error} =
               apply(@table, :build, [[a, b], %{"look" => {:b, :inspect}}])

      assert error.key == "look"

      assert error.reason ==
               {:command_override_conflict, "look",
                %{configured: {:b, :inspect}, variants: [{:a, :look}, {:b, :inspect}]}}

      assert Exception.message(error) =~ "look"
    end

    test "a nonclaiming runtime target on an all-variant verb is invalid" do
      a = F.command_descriptor(:a, :look, ["look"], variant: true)
      b = F.command_descriptor(:b, :inspect, ["look"], variant: true, requires: [:a])
      c = F.command_descriptor(:c, :other, ["other"])

      assert {:error, error} =
               apply(@table, :build, [[a, b, c], %{"look" => {:c, :other}}])

      assert error.key == "look"
      assert error.plugins == []

      assert error.reason ==
               {:invalid_command_override, {:nonclaiming_target, "look", {:c, :other}}}
    end

    test "mixed variant and ordinary claimants conflict" do
      a = F.command_descriptor(:a, :look, ["look"], variant: true)
      b = F.command_descriptor(:b, :inspect, ["look"])

      assert {:error, %{reason: {:verb_conflict, "look", claimants}}} =
               apply(@table, :build, [[a, b], %{}])

      assert MapSet.new(Enum.map(claimants, & &1.key)) ==
               MapSet.new([{:a, :look}, {:b, :inspect}])
    end

    test "variant cannot declare overrides" do
      b = F.command_descriptor(:b, :inspect, ["look"], variant: true)

      a =
        F.command_descriptor(:a, :look, ["look"],
          variant: true,
          requires: [:b],
          overrides: {:b, :inspect}
        )

      assert {:error, %{reason: {:invalid_command, _}}} = apply(@table, :build, [[b, a], %{}])
    end
  end
end
