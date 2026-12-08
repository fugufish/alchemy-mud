defmodule AlchemyMccp.SiblingCoexistenceTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.{Connection, TestPipeline}
  @handler Module.concat([AlchemyMccp, Handler])

  test "S7 baseline and sibling negotiation and SB payloads work while MCCP output is active" do
    handlers = [
      AlchemyTelnet.Handler,
      {@handler, notify: self()},
      {AlchemyMccp.TestSibling201, notify: self()}
    ]

    wire =
      TestPipeline.open(:test_transport,
        handlers: handlers,
        session: {AlchemyCore.TestSession, notify: self()}
      )

    conn = TestPipeline.conn_pid(wire)
    assert {:ok, <<255, 251, 86>>} = TestPipeline.recv(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 86>>)
    assert {:ok, <<255, 250, 86, 255, 240>>} = TestPipeline.recv(wire)
    assert_receive {:alchemy_mccp, :negotiated, {:do, 86}, {:yes, :empty}}, 1_000
    inflater = inflate_open()

    for option <- [0, 3] do
      assert :ok = TestPipeline.send_bytes(wire, <<255, 253, option>>)
      assert {:ok, reply} = TestPipeline.recv(wire)
      assert inflate(inflater, reply) == <<255, 251, option>>
    end

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 201>>)
    assert {:ok, reply} = TestPipeline.recv(wire)
    assert inflate(inflater, reply) == <<255, 251, 201>>
    assert_receive {:mccp_sibling, 201, :negotiated, {:do, 201}}, 1_000

    assert :ok = TestPipeline.send_bytes(wire, <<255, 250, 201, "a", 255, 255, "b", 255, 240>>)

    assert_receive {:mccp_sibling, 201, :decoded, {:subnegotiation, 201, <<"a", 255, "b">>}},
                   1_000

    assert_receive {:session_frame, ^conn, {:mccp_sibling_sb, 201, <<"a", 255, "b">>}}, 1_000

    assert :ok = Connection.push(conn, {:text, "a\nb"})
    assert {:ok, text} = TestPipeline.recv(wire)
    assert inflate(inflater, text) == "a\r\nb"

    options = Connection.info(conn).options
    assert options[86].local == :yes
    assert options[0].local == :yes
    assert options[3].local == :yes
    assert options[201].local == :yes

    for option <- [0, 3, 201] do
      refute_received {:alchemy_mccp, _, {_, ^option}, _}
    end
  end

  defp inflate_open do
    z = :zlib.open()
    :ok = :zlib.inflateInit(z)
    z
  end

  defp inflate(z, bytes), do: IO.iodata_to_binary(:zlib.inflate(z, bytes))
end
