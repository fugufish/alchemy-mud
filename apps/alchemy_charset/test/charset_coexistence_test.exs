defmodule AlchemyCharset.CoexistenceTest do
  use ExUnit.Case, async: true

  alias AlchemyCharset.Wire
  alias AlchemyCore.TestPipeline

  @handler Module.concat([AlchemyCharset, Handler])
  @telnet Module.concat([AlchemyTelnet, Handler])

  test "S9 charset and telnet registrations own disjoint options" do
    assert {:ok, snapshot} = AlchemyCore.PluginLoader.load([:alchemy_charset, :alchemy_telnet])

    registrations =
      snapshot.registrations
      |> Enum.filter(&(&1.type == :protocol_handlers))
      |> Enum.sort_by(& &1.key)

    assert [:charset, :telnet_baseline] = Enum.map(registrations, & &1.key)
    assert [charset, telnet] = registrations
    assert apply(charset.module, :options, []) == [42]
    assert apply(telnet.module, :options, []) == [0, 3, 6]
    refute Enum.any?(apply(charset.module, :options, []), &(&1 in [0, 3, 6]))
  end

  test "S9 each handler answers only the options it owns" do
    wire =
      TestPipeline.open(:test_transport,
        handlers: [
          {@handler, notify: self()},
          {@telnet, notify: self()},
          {AlchemyCharset.TestSibling, notify: self()}
        ],
        session: {AlchemyCore.TestSession, notify: self()}
      )
      |> Wire.drain_offer()

    conn = TestPipeline.conn_pid(wire)

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 0>>)
    Wire.assert_recv(wire, <<255, 251, 0>>)

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 3>>)
    Wire.assert_recv(wire, <<255, 251, 3>>)

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 6>>)
    Wire.assert_recv(wire, <<255, 251, 6>>)
    Wire.assert_recv(wire, <<255, 252, 6>>)

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 201>>)
    Wire.assert_recv(wire, <<255, 251, 201>>)
    assert_receive {:sibling, :negotiated, {:do, 201}}
    refute_received {:alchemy_charset, _, _, _}

    assert :ok = TestPipeline.send_bytes(wire, Wire.do42())
    Wire.assert_recv(wire, Wire.request())
    assert_negotiated({:do, 42}, {:yes, :empty}, {:wantyes, :empty})

    assert :ok = TestPipeline.send_bytes(wire, Wire.will42())
    Wire.assert_silent(wire)
    assert_negotiated({:will, 42}, {:yes, :empty}, {:yes, :empty})

    assert :ok =
             TestPipeline.send_bytes(wire, <<255, 250, 201, "a", 255, 255, "b", 255, 240>>)

    assert_receive {:session_frame, ^conn, {:sibling_sb, <<"a", 255, "b">>}}
    refute_received {:alchemy_charset, :negotiated, _, _}

    assert :ok = TestPipeline.send_bytes(wire, Wire.sb(<<2, "UTF-8">>))
    assert_receive {:session_frame, ^conn, {:charset, %{status: :agreed, name: "UTF-8"}}}
    refute_received {:sibling, :saw, {:subnegotiation, 42, _}}

    assert :ok = TestPipeline.send_bytes(wire, Wire.sb(<<1, 32, "UTF-8">>))
    Wire.assert_recv(wire, Wire.accepted("UTF-8"))
    assert_receive {:session_frame, ^conn, {:charset, %{status: :agreed, name: "UTF-8"}}}
    refute_received {:sibling, :saw, {:subnegotiation, 42, _}}

    assert :ok = TestPipeline.send_bytes(wire, Wire.sb(<<4, 1>>))
    Wire.assert_recv(wire, Wire.ttable_rejected())
    refute_received {:sibling, :saw, {:subnegotiation, 42, _}}
  end

  defp assert_negotiated(event, us, him) do
    assert_receive {:alchemy_charset, :negotiated, ^event, negotiated}
    assert negotiated == %{us: us, him: him}
  end
end
