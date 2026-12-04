defmodule AlchemyCore.PluginLoaderUnlistedTest do
  use ExUnit.Case

  alias AlchemyCore.{TestFixtures, TestPluginStartup}

  @types [
    :protocol_handlers,
    :entity_types,
    :commands,
    :rulesets,
    :event_handlers,
    :scheduled_systems
  ]

  test "S8 loaded but unconfigured plugin stays absent from every registry" do
    TestFixtures.load([:unlisted])
    assert Code.ensure_loaded?(TestFixtures.module(:unlisted))
    assert {:ok, snapshot} = apply(AlchemyCore.PluginLoader, :load, [[]])
    assert snapshot.ids == []

    TestPluginStartup.with_peer([], [:unlisted], fn peer, result, listener ->
      assert {:ok, _} = result
      assert is_pid(listener)
      assert :peer.call(peer, Code, :ensure_loaded?, [TestFixtures.module(:unlisted)])

      for type <- @types do
        assert :error = :peer.call(peer, AlchemyCore.PluginRegistry, :fetch, [type, :unlisted])
      end
    end)
  end
end
