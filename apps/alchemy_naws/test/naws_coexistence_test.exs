defmodule AlchemyNaws.CoexistenceTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.TestPipeline
  alias AlchemyNaws.TestWire
  @handler Module.concat([AlchemyNaws, Handler])

  test "S7 registrations and option sets are disjoint" do
    assert {:ok, %{registrations: registrations}} =
             AlchemyCore.PluginLoader.load([:alchemy_naws, :alchemy_telnet])

    handlers =
      for %{type: :protocol_handlers, key: key, module: module} <- registrations,
          do: {key, module}

    assert Map.new(handlers) == %{naws: @handler, telnet_baseline: AlchemyTelnet.Handler}
    assert apply(@handler, :options, []) == [31]

    assert MapSet.disjoint?(
             MapSet.new(apply(@handler, :options, [])),
             MapSet.new(AlchemyTelnet.Handler.options())
           )
  end

  test "S7 NAWS, Telnet, and sibling each own their traffic" do
    wire =
      TestWire.open([
        {AlchemyTelnet.Handler, notify: self()},
        {AlchemyNaws.TestSibling, notify: self()}
      ])

    conn = TestPipeline.conn_pid(wire)

    for {option, reply} <- [{0, <<255, 251, 0>>}, {3, <<255, 251, 3>>}] do
      assert :ok = TestPipeline.send_bytes(wire, <<255, 253, option>>)
      assert {:ok, ^reply} = TestPipeline.recv(wire)
    end

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 6>>)
    assert {:ok, <<255, 251, 6>>} = TestPipeline.recv(wire)
    assert {:ok, <<255, 252, 6>>} = TestPipeline.recv(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 201>>)
    assert {:ok, <<255, 251, 201>>} = TestPipeline.recv(wire)
    assert_receive {:sibling, :negotiated, {:do, 201}}
    refute_received {:alchemy_naws, _, _, _}

    TestWire.enable(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 250, 201, "a", 255, 255, "b", 255, 240>>)
    assert_receive {:session_frame, ^conn, {:sibling_sb, <<"a", 255, "b">>}}
    refute_received {:alchemy_naws, _, _, _}
    assert :ok = TestWire.send_sb(wire, <<0, 80, 0, 24>>)
    assert_receive {:session_frame, ^conn, {:naws, %{width: 80, height: 24}}}
    refute_receive {:sibling, :saw, {:subnegotiation, 31, _}}, 100
  end
end
