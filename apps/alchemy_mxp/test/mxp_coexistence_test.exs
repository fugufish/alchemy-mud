defmodule AlchemyMxp.CoexistenceTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.{Connection, PluginLoader, TestPipeline}
  alias AlchemyMxp.{Handler, TestSibling, TestWire}

  test "S7 MXP and baseline Telnet registrations own disjoint options" do
    assert {:ok, %{registrations: registrations}} =
             PluginLoader.load([:alchemy_mxp, :alchemy_telnet])

    handlers =
      for %{type: :protocol_handlers, key: key, module: module} <- registrations,
          do: {key, module}

    assert Map.new(handlers) == %{mxp: Handler, telnet_baseline: AlchemyTelnet.Handler}
    assert Handler.options() == [91]
    assert AlchemyTelnet.Handler.options() == [0, 3, 6]

    assert MapSet.disjoint?(
             MapSet.new(Handler.options()),
             MapSet.new(AlchemyTelnet.Handler.options())
           )

    state = TestWire.init_state()
    assert {:frames, [], ^state} = Handler.decode({:subnegotiation, 91, <<>>}, state)
    assert {:pass, ^state} = Handler.decode({:subnegotiation, 201, "a"}, state)
    assert {:pass, ^state} = Handler.decode({:line, "hi"}, state)
  end

  test "S7 MXP, Telnet, and a sibling each receive only their own traffic" do
    wire =
      TestWire.open([
        {AlchemyTelnet.Handler, notify: self()},
        {TestSibling, notify: self()}
      ])

    conn = TestPipeline.conn_pid(wire)
    assert TestWire.take(wire) == TestWire.will()

    for {option, reply} <- [{0, <<255, 251, 0>>}, {3, <<255, 251, 3>>}] do
      assert :ok = TestPipeline.send_bytes(wire, <<255, 253, option>>)
      assert TestWire.take(wire) == reply
      assert Connection.info(conn).options[option].local == :yes
    end

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 6>>)
    assert TestWire.take(wire) == <<255, 251, 6, 255, 252, 6>>

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 201>>)
    assert TestWire.take(wire) == <<255, 251, 201>>
    assert_receive {:mxp_sibling, :negotiated, {:do, 201}}, 1_000
    assert Connection.info(conn).options[201].local == :yes

    assert :ok =
             TestPipeline.send_bytes(wire, <<255, 250, 201, "a", 255, 255, "b", 255, 240>>)

    assert_receive {:mxp_sibling, :decoded, {:subnegotiation, 201, <<"a", 255, "b">>}}, 1_000
    assert_receive {:session_frame, ^conn, {:mxp_sibling_sb, <<"a", 255, "b">>}}, 1_000

    assert :ok = TestPipeline.send_bytes(wire, TestWire.do_bytes())
    assert TestWire.take(wire) == TestWire.start_bytes()
    assert_receive {:session_frame, ^conn, {:mxp, :active}}, 200
    assert Connection.info(conn).options[91].local == :yes
    refute_received {:mxp_sibling, :negotiated, {:do, 91}}

    assert :ok = TestPipeline.send_bytes(wire, <<255, 250, 91, 255, 240>>)
    assert TestWire.take(wire) == <<>>
    refute_receive {:mxp_sibling, :saw, {:subnegotiation, 91, _}}, 50
    refute_receive {:session_frame, ^conn, _}, 50

    assert :ok = TestPipeline.send_bytes(wire, TestWire.do_bytes())
    assert TestWire.take(wire) == <<>>
    refute_received {:session_frame, ^conn, {:mxp, _}}
  end
end
