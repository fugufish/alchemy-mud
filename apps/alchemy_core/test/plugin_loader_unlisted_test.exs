defmodule AlchemyCore.PluginLoaderUnlistedTest do
  use ExUnit.Case

  alias AlchemyCore.{TestFixtures, TestPluginStartup}

  @types [
    :protocol_handlers,
    :entity_types,
    :components,
    :commands,
    :rulesets,
    :event_handlers,
    :scheduled_systems,
    :data_packages
  ]

  test "registration types include :data_packages in this order" do
    assert @types == Alchemy.Plugin.Registration.types()
  end

  test "S8 loaded but unconfigured plugin stays absent from every registry" do
    TestFixtures.load([:unlisted])
    assert Code.ensure_loaded?(TestFixtures.module(:unlisted))
    keys = TestFixtures.module(:unlisted).keys()

    # The fixture covers every registration type.
    assert Enum.sort(Keyword.keys(keys)) == Enum.sort(@types)
    assert {:ok, snapshot} = apply(AlchemyCore.PluginLoader, :load, [[]])
    assert snapshot.ids == []

    TestPluginStartup.with_peer([], [:unlisted], fn peer, result, listener ->
      assert {:ok, _} = result
      assert is_pid(listener)
      assert :peer.call(peer, Code, :ensure_loaded?, [TestFixtures.module(:unlisted)])

      for type <- @types do
        key = Keyword.fetch!(keys, type)
        assert :error = :peer.call(peer, AlchemyCore.PluginRegistry, :fetch, [type, key])
      end
    end)
  end
end
