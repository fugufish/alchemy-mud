defmodule AlchemyNaws.CoreRegressionTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.TestPipeline
  alias AlchemyNaws.TestWire

  defp open(overrides \\ []) do
    TestWire.open(
      [
        {AlchemyTelnet.Handler, notify: self()},
        {AlchemyCore.TestProtocol.Line, notify: self()},
        {AlchemyNaws.TestSibling, notify: self()}
      ],
      overrides
    )
  end

  test "S8 split IAC and SB match one-write control" do
    split = open()
    control = open()
    split_conn = TestPipeline.conn_pid(split)
    control_conn = TestPipeline.conn_pid(control)
    bytes = <<255, 253, 0, 255, 250, 201, "a", 255, 255, "b", 255, 240>>
    for <<byte <- bytes>>, do: assert(:ok = TestPipeline.send_bytes(split, <<byte>>))
    assert :ok = TestPipeline.send_bytes(control, bytes)

    for {wire, conn} <- [{split, split_conn}, {control, control_conn}] do
      assert {:ok, <<255, 251, 0>>} = TestPipeline.recv(wire)
      assert_receive {:session_frame, ^conn, {:sibling_sb, <<"a", 255, "b">>}}
    end

    for wire <- [split, control], do: TestWire.enable(wire)
    sb = IO.iodata_to_binary(TestWire.sb(<<0, 80, 0, 24>>))
    for <<byte <- sb>>, do: assert(:ok = TestPipeline.send_bytes(split, <<byte>>))
    assert :ok = TestPipeline.send_bytes(control, sb)
    assert_receive {:session_frame, ^split_conn, {:naws, %{width: 80, height: 24}}}
    assert_receive {:session_frame, ^control_conn, {:naws, %{width: 80, height: 24}}}
  end

  test "S8 escaped data byte reaches line" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<"x", 255, 255, "y\r\n">>)
    assert_receive {:session_frame, ^conn, {:test_line, <<"x", 255, "y">>}}
  end

  test "S8 oversized sibling and NAWS bodies leave later lines usable" do
    wire = open(max_frame_bytes: 1_024, oversize_policy: :truncate)
    conn = TestPipeline.conn_pid(wire)
    TestWire.enable(wire)

    assert :ok =
             TestPipeline.send_bytes(wire, [
               <<255, 250, 201>>,
               :binary.copy("A", 4_096),
               <<255, 240>>
             ])

    assert_receive {:session_frame, ^conn, {:sibling_sb, payload}}
    assert byte_size(payload) == 1_024
    assert :ok = TestPipeline.send_bytes(wire, "first\r\n")
    assert_receive {:session_frame, ^conn, {:test_line, "first"}}

    assert :ok =
             TestPipeline.send_bytes(wire, [
               <<255, 250, 31>>,
               :binary.copy("A", 4_096),
               <<255, 240>>
             ])

    refute_receive {:session_frame, ^conn, {:naws, _}}, 100
    assert :ok = TestPipeline.send_bytes(wire, "second\r\n")
    assert_receive {:session_frame, ^conn, {:test_line, "second"}}
  end

  test "S8 unowned positive verbs are repeatedly refused" do
    wire = open()

    for _ <- 1..3 do
      assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 99>>)
      assert {:ok, <<255, 252, 99>>} = TestPipeline.recv(wire)
    end

    for _ <- 1..3 do
      assert :ok = TestPipeline.send_bytes(wire, <<255, 251, 99>>)
      assert {:ok, <<255, 254, 99>>} = TestPipeline.recv(wire)
    end

    assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 99, 255, 252, 99>>)
    assert {:timeout, _} = catch_exit(TestPipeline.recv(wire, 200))
    refute_received {:alchemy_naws, _, _, _}
    refute_received {:alchemy_telnet, _, _, _}
  end
end
