defmodule AlchemyCore.PluginUnavailableStartupTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.TestPluginStartup

  test "OTP wraps a tagged child refusal at the worker supervisor boundary" do
    original = Process.flag(:trap_exit, true)

    try do
      assert {:error,
              {:shutdown,
               {:failed_to_start_child,
                {:unavailable, AlchemyCore.TestFixtures.UnavailableWorker},
                {:plugin_unavailable, :x}}}} =
               Supervisor.start_link(
                 AlchemyCore.PluginWorkerSupervisor,
                 {:unavailable, [{AlchemyCore.TestFixtures.UnavailableWorker, []}]}
               )
    after
      Process.flag(:trap_exit, original)
    end
  end

  test "a tagged plugin refusal skips only its subtree" do
    TestPluginStartup.with_peer([:unavailable], fn peer, result, listener ->
      assert {:ok, started} = result
      assert :alchemy_core in started
      assert is_pid(listener)

      children =
        :peer.call(peer, Supervisor, :which_children, [AlchemyCore.PluginSupervisor])

      refute Enum.any?(children, fn {id, _, _, _} -> id == {:plugin, :unavailable} end)
    end)
  end

  test "an untagged plugin startup error still aborts core" do
    TestPluginStartup.with_peer([:other_failure], fn _peer, result, listener ->
      assert {:error,
              {:alchemy_core,
               {{:shutdown, {:failed_to_start_child, AlchemyCore.PluginSupervisor, reason}}, _}}} =
               result

      assert inspect(reason) =~ ":other"
      assert listener == nil
    end)
  end
end
