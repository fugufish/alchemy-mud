defmodule AlchemyMlsp.CoexistenceTest do
  use ExUnit.Case, async: true
  import AlchemyMlsp.Wire
  alias AlchemyCore.{Connection, TestPipeline}
  @mlsp Module.concat(["AlchemyMlsp"])

  setup do
    assert Code.ensure_loaded?(AlchemyMtts.Handler)
    assert Code.ensure_loaded?(AlchemyTelnet.Handler)
    :ok
  end

  test "S6 MLSP adds no handler and leaves T9, T6 and core behavior intact" do
    assert {:ok, snapshot} =
             AlchemyCore.PluginLoader.load([:alchemy_telnet, :alchemy_mtts, :alchemy_mlsp])

    assert snapshot.ids == [:telnet, :mtts, :mlsp]
    registrations = Enum.filter(snapshot.registrations, &(&1.type == :protocol_handlers))
    assert Enum.map(registrations, & &1.owner) == [:telnet, :mtts]
    assert Enum.map(registrations, & &1.key) == [:telnet_baseline, :mtts]
    refute Enum.any?(snapshot.registrations, &(&1.owner == :mlsp))
    handlers = Enum.map(registrations, & &1.module)
    assert handlers == [AlchemyTelnet.Handler, AlchemyMtts.Handler]

    wire = open(handlers)
    conn = TestPipeline.conn_pid(wire)
    recv_exact(wire, do24())
    step(wire, will24(), send24())
    step(wire, is("Mudlet"), send24())

    assert apply(@mlsp, :send, [conn, {:send, "x", "y"}]) == :ok
    recv_exact(wire, link_bytes({:send, "x", "y"}))

    step(wire, <<255, 253, 0>>, <<255, 251, 0>>)
    assert Connection.info(conn).options[0].local == :yes
    step(wire, <<255, 253, 3>>, <<255, 251, 3>>)
    assert Connection.info(conn).options[3].local == :yes
    step(wire, <<255, 253, 6>>, <<255, 251, 6, 255, 252, 6>>)

    step(wire, is("xterm"), send24())
    step(wire, is("MTTS 1037"), send24())
    assert :ok = TestPipeline.send_bytes(wire, is("MTTS 1037"))
    assert_receive {:session_frame, ^conn, {:mtts, %{bitvector: 1037, flags: %{mslp: true}}}}
    refute_receive {:session_frame, ^conn, {:mtts, _}}, 100

    assert :ok = TestPipeline.send_bytes(wire, "lo")
    assert :ok = TestPipeline.send_bytes(wire, "ok\r\n")
    assert_receive {:session_frame, ^conn, {:line, "look"}}

    assert :ok =
             TestPipeline.send_bytes(wire, [
               <<255, 250, 99>>,
               :binary.copy("A", 4_096),
               <<255, 240>>
             ])

    assert Process.alive?(conn)
    assert :ok = TestPipeline.send_bytes(wire, "still here\r\n")
    assert_receive {:session_frame, ^conn, {:line, "still here"}}

    for _ <- 1..2, do: step(wire, <<255, 253, 99>>, <<255, 252, 99>>)
    for _ <- 1..2, do: step(wire, <<255, 251, 99>>, <<255, 254, 99>>)
  end

  defp open(handlers) do
    TestPipeline.open(:test_transport,
      handlers: handlers,
      session: {AlchemyCore.TestSession, notify: self()},
      max_frame_bytes: 1_024,
      oversize_policy: :truncate
    )
  end
end
