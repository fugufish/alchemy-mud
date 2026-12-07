defmodule AlchemyEor.SiblingCoexistenceTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.{Connection, TestPipeline}
  @handler Module.concat([AlchemyEor, Handler])

  test "S6 baseline and sibling options retain their negotiation and SB payloads" do
    handlers = [
      AlchemyTelnet.Handler,
      {@handler, notify: self()},
      {AlchemyEor.TestSibling201, notify: self()},
      {AlchemyEor.TestSibling202, notify: self()},
      {AlchemyEor.TestSibling203, notify: self()}
    ]

    wire =
      TestPipeline.open(:test_transport,
        handlers: handlers,
        session: {AlchemyCore.TestSession, notify: self()}
      )

    conn = TestPipeline.conn_pid(wire)
    assert {:ok, <<255, 251, 25>>} = TestPipeline.recv(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 3>>)
    assert {:ok, <<255, 251, 3>>} = TestPipeline.recv(wire)

    for option <- [201, 202, 203] do
      assert :ok = TestPipeline.send_bytes(wire, <<255, 253, option>>)
      assert {:ok, <<255, 251, ^option>>} = TestPipeline.recv(wire)
      assert_receive {:eor_sibling, ^option, :negotiated, {:do, ^option}}, 1_000
      assert Connection.info(conn).options[option].local == :yes

      assert :ok =
               TestPipeline.send_bytes(wire, <<255, 250, option, "a", 255, 255, "b", 255, 240>>)

      assert_receive {:eor_sibling, ^option, :decoded,
                      {:subnegotiation, ^option, <<"a", 255, "b">>}},
                     1_000

      assert_receive {:session_frame, ^conn, {:eor_sibling_sb, ^option, <<"a", 255, "b">>}},
                     1_000
    end

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 25>>)
    assert {:timeout, _} = catch_exit(TestPipeline.recv(wire, 200))
    assert Connection.info(conn).options[25].local == :yes
    assert_receive {:alchemy_eor, :negotiated, {:do, 25}, {:yes, :empty}}, 1_000
    refute_received {:alchemy_eor, _, _, _}
  end
end
