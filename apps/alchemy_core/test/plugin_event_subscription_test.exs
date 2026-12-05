defmodule AlchemyCore.PluginEventSubscriptionTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.{TestFixtures, TestPluginStartup}

  test "S8 only the plugin whose filter matches receives the event" do
    TestFixtures.load([:event_a, :event_b])

    TestPluginStartup.with_peer([:event_a, :event_b], fn peer, result, listener ->
      assert {:ok, _} = result
      assert is_pid(listener)

      attrs = %{
        type: :fixture_a_event,
        schema_version: 1,
        source: {:plugin, :event_a},
        target: make_ref(),
        payload: %{}
      }

      assert {:ok, _event, results} = peer_dispatch(peer, attrs)
      assert results == [{{:plugin, :event_a, {:event_a, :listener}}, :event_a}]
    end)
  end

  test "plugins with the same non-exclusive filter both run in order" do
    TestFixtures.load([:same_filter_a, :same_filter_b])

    TestPluginStartup.with_peer([:same_filter_a, :same_filter_b], fn peer, result, listener ->
      assert {:ok, _} = result
      assert is_pid(listener)

      attrs = %{
        type: :fixture_same_event,
        schema_version: 1,
        source: {:system, :test},
        target: make_ref(),
        payload: %{}
      }

      assert {:ok, _event, results} = peer_dispatch(peer, attrs)

      assert results == [
               {{:plugin, :same_filter_b, {:same_filter_b, :listener}}, :same_filter_b},
               {{:plugin, :same_filter_a, {:same_filter_a, :listener}}, :same_filter_a}
             ]
    end)
  end

  test "S9 duplicate exclusive handler keys fail startup and name both plugins" do
    TestFixtures.load([:exclusive_b, :exclusive_a])
    apps = [TestFixtures.app(:exclusive_b), TestFixtures.app(:exclusive_a)]

    assert {:error, error} = apply(AlchemyCore.PluginLoader, :load, [apps])
    assert error.__struct__ == AlchemyCore.PluginLoader.Error
    assert error.reason == {:duplicate_exclusive_key, :event_handlers}
    assert error.plugins == [:exclusive_a, :exclusive_b]
    assert error.key == :fixture_resolver

    TestPluginStartup.with_peer([:exclusive_b, :exclusive_a], fn _peer, result, listener ->
      assert match?({:error, _}, result)

      for name <- ["exclusive_a", "exclusive_b", "fixture_resolver"] do
        assert inspect(result) =~ name
      end

      assert listener == nil
    end)
  end

  defp peer_dispatch(peer, attrs) do
    :peer.call(peer, :erlang, :apply, [AlchemyCore.EventBus, :dispatch, [attrs]], 15_000)
  end
end
