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
end
