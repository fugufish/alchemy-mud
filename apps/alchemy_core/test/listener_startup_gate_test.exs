defmodule AlchemyCore.ListenerStartupGateTest do
  use ExUnit.Case, async: false
  alias AlchemyCore.TestPluginStartup

  test "S2 invalid plugin prevents listener from opening configured MUD_PORT" do
    mud_port = Application.fetch_env!(:alchemy_core, :mud_port)
    assert mud_port == String.to_integer(System.fetch_env!("MUD_PORT"))
    {:ok, probe} = :gen_tcp.listen(mud_port, [:binary, active: false, reuseaddr: true])
    :ok = :gen_tcp.close(probe)

    TestPluginStartup.with_peer(
      [:missing],
      [:missing],
      [{:alchemy_core, AlchemyCore.TcpListener, [port: mud_port]}],
      fn _peer, result, listener ->
        assert match?(
                 {:error,
                  {:alchemy_core,
                   {{:shutdown, {:failed_to_start_child, AlchemyCore.PluginSupervisor, _}}, _}}},
                 result
               )

        assert listener == nil

        assert {:error, :econnrefused} =
                 :gen_tcp.connect(~c"127.0.0.1", mud_port, [], 500)
      end
    )
  end

  test "a command verb conflict prevents the configured listener from opening" do
    mud_port = Application.fetch_env!(:alchemy_core, :mud_port)
    assert mud_port == String.to_integer(System.fetch_env!("MUD_PORT"))
    {:ok, probe} = :gen_tcp.listen(mud_port, [:binary, active: false, reuseaddr: true])
    :ok = :gen_tcp.close(probe)

    TestPluginStartup.with_peer(
      [:cmd_a, :cmd_b],
      [:cmd_a, :cmd_b],
      [{:alchemy_core, AlchemyCore.TcpListener, [port: mud_port]}],
      fn _peer, result, listener ->
        assert {:error,
                {:alchemy_core,
                 {{:shutdown,
                   {:failed_to_start_child, AlchemyCore.PluginSupervisor,
                    {:shutdown,
                     %AlchemyCore.PluginLoader.Error{reason: {:verb_conflict, "look", claimants}}}}},
                  _}}} = result

        assert MapSet.new(Enum.map(claimants, & &1.key)) ==
                 MapSet.new([{:cmd_a, :look}, {:cmd_b, :inspect}])

        assert listener == nil
        assert {:error, :econnrefused} = :gen_tcp.connect(~c"127.0.0.1", mud_port, [], 500)
      end
    )
  end

  test "a command registration and its verb resolve to the same entry after boot" do
    TestPluginStartup.with_peer([:cmd_a], fn peer, result, listener ->
      assert {:ok, _} = result
      assert is_pid(listener)

      key = {:cmd_a, :look}

      assert {:ok, registration} =
               :peer.call(peer, AlchemyCore.PluginRegistry, :fetch, [:commands, key])

      assert registration == :peer.call(peer, AlchemyCore.PluginRegistry, :fetch_verb, ["look"])
      assert registration.owner == :cmd_a
    end)
  end

  test "runtime command overrides select a claimant during application boot" do
    TestPluginStartup.with_peer(
      [:cmd_a, :cmd_b],
      [:cmd_a, :cmd_b],
      [{:alchemy_runtime, :command_overrides, %{"look" => {:cmd_b, :inspect}}}],
      fn peer, result, listener ->
        assert {:ok, _} = result
        assert is_pid(listener)

        assert {:ok, registration} =
                 :peer.call(peer, AlchemyCore.PluginRegistry, :fetch, [
                   :commands,
                   {:cmd_b, :inspect}
                 ])

        assert registration == :peer.call(peer, AlchemyCore.PluginRegistry, :fetch_verb, ["look"])
      end
    )
  end
end
