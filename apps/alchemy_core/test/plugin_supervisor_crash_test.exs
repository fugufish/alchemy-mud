defmodule AlchemyCore.PluginSupervisorCrashTest do
  use ExUnit.Case

  alias AlchemyCore.TestPluginStartup

  test "peer helper boots an empty plugin list" do
    TestPluginStartup.with_peer([], fn _peer, result, listener ->
      assert {:ok, started} = result
      assert :alchemy_core in started
      assert is_pid(listener)
    end)
  end

  test "S7 repeated worker crashes stop its subtree and leave core and listener alive" do
    TestPluginStartup.with_peer([:crash], fn peer, result, listener ->
      assert {:ok, _} = result
      assert is_pid(listener)

      observation = :peer.call(peer, TestPluginStartup, :observe_crash, [], 15_000)
      assert observation.down == {:down, :shutdown}
      assert observation.children == []

      for key <- [:plugin_supervisor, :core_supervisor, :listener] do
        assert {pid, pid} = Map.fetch!(observation, key)
        assert is_pid(pid)
      end

      assert observation.alive?
    end)
  end

  test "a worker that fails its first start aborts boot" do
    TestPluginStartup.with_peer([:crash_first], fn _peer, result, listener ->
      assert {:error,
              {:alchemy_core,
               {{:shutdown, {:failed_to_start_child, AlchemyCore.PluginSupervisor, _}}, _}}} =
               result

      assert inspect(result) =~ "fixture_initial_failure"
      assert listener == nil
    end)
  end

  # S8: AlchemyWeb.Supervisor itself (not a grandchild) is killed more than
  # three times within five seconds, exhausting the unchanged outer
  # PluginWorkerSupervisor restart budget (max_restarts: 3, max_seconds: 5).
  # That shuts the temporary web subtree down and drops it from
  # AlchemyCore.PluginSupervisor's children, while core TCP stays alive.
  test "S8: repeated kills of AlchemyWeb.Supervisor itself exhaust the plugin worker budget" do
    TestPluginStartup.with_web_peer([], fn peer, result ->
      assert {:ok, _started} = result

      observation =
        :peer.call(peer, TestPluginStartup, :observe_web_supervisor_crash, [4], 15_000)

      assert observation.down == {:down, :shutdown}
      assert observation.children == []
      assert observation.listener_alive
      assert observation.tcp_connect
    end)
  end
end
