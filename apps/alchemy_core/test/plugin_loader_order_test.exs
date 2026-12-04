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
end
