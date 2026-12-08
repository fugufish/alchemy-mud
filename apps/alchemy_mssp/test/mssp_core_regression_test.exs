defmodule AlchemyMssp.CoreRegressionTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.Connection
  alias AlchemyCore.TestPipeline
  alias AlchemyMssp.TestStatus
  alias AlchemyMssp.TestWire

  @handler Module.concat([AlchemyMssp, Handler])

  test "S10 split-write reassembly is unchanged when MSSP is absent or refused" do
    without = run_split(false)
    with_mssp = run_split(true)
    assert without.replies == with_mssp.replies
    assert without.frames == with_mssp.frames
    assert without.notifies == with_mssp.notifies
    refute_sb70(without.replies ++ with_mssp.replies)
    refute Map.has_key?(without.options, 70)
  end

  test "S10 escaped IAC IAC reaches the line frame with MSSP absent or refused" do
    without = run_iac(false)
    with_mssp = run_iac(true)
    assert without.replies == with_mssp.replies
    assert without.frames == with_mssp.frames
    refute_sb70(without.replies ++ with_mssp.replies)
    refute Map.has_key?(without.options, 70)
  end

  test "S10 an oversized subnegotiation still leaves the next line with MSSP absent or refused" do
    without = run_oversize(false)
    with_mssp = run_oversize(true)
    assert without.replies == with_mssp.replies
    assert without.frames == with_mssp.frames
    refute_sb70(without.replies ++ with_mssp.replies)
    refute Map.has_key?(without.options, 70)
  end

  test "S10 unowned option 99 is refused the same way with MSSP absent or refused" do
    without = run_refusal(false)
    with_mssp = run_refusal(true)
    assert without.replies == with_mssp.replies
    assert without.frames == with_mssp.frames
    refute_sb70(without.replies ++ with_mssp.replies)
    refute Map.has_key?(without.options, 70)
  end

  defp run_split(mssp?) do
    split = open_refused(mssp?)
    control = open_refused(mssp?)
    bytes = <<255, 253, 0, 255, 250, 201, "a", 255, 255, "b", 255, 240>>

    for <<byte <- bytes>> do
      assert :ok = TestPipeline.send_bytes(split, <<byte>>)
    end

    assert :ok = TestPipeline.send_bytes(control, bytes)
    assert {:ok, split_reply} = TestPipeline.recv(split)
    assert {:ok, control_reply} = TestPipeline.recv(control)
    assert split_reply == <<255, 251, 0>>
    assert control_reply == <<255, 251, 0>>
    assert :ok = TestWire.refute_bytes(split, 200)
    assert :ok = TestWire.refute_bytes(control, 200)

    split_conn = TestPipeline.conn_pid(split)
    control_conn = TestPipeline.conn_pid(control)
    refute_received {:session_frame, ^split_conn, _}
    refute_received {:session_frame, ^control_conn, _}
    assert_receive {:alchemy_telnet, :negotiated, {:do, 0}, split_state}
    assert_receive {:alchemy_telnet, :negotiated, {:do, 0}, control_state}
    refute_received {:alchemy_telnet, _, _, _}
    refute_received {:alchemy_mssp, :negotiated, _}

    %{
      replies: [split_reply, control_reply],
      frames: [],
      notifies: [split_state, control_state],
      options: Connection.info(split_conn).options
    }
  end

  defp run_iac(mssp?) do
    wire = open_refused(mssp?)
    conn = TestPipeline.conn_pid(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<"x", 255, 255, "y\r\n">>)
    assert_receive {:session_frame, ^conn, {:test_line, <<"x", 255, "y">>}}
    refute_received {:alchemy_telnet, _, _, _}
    refute_received {:alchemy_mssp, :negotiated, _}
    assert :ok = TestWire.refute_bytes(wire, 200)

    %{
      replies: [],
      frames: [{:test_line, <<"x", 255, "y">>}],
      options: Connection.info(conn).options
    }
  end

  defp run_oversize(mssp?) do
    wire = open_refused(mssp?, max_frame_bytes: 1_024, oversize_policy: :truncate)
    conn = TestPipeline.conn_pid(wire)

    assert :ok =
             TestPipeline.send_bytes(wire, [
               <<255, 250, 201>>,
               :binary.copy("A", 4_096),
               <<255, 240>>
             ])

    refute_received {:session_frame, ^conn, _}
    assert :ok = TestPipeline.send_bytes(wire, "still here\r\n")
    assert_receive {:session_frame, ^conn, {:test_line, "still here"}}
    assert :ok = TestWire.refute_bytes(wire, 200)

    %{
      replies: [],
      frames: [{:test_line, "still here"}],
      options: Connection.info(conn).options
    }
  end

  defp run_refusal(mssp?) do
    wire = open_refused(mssp?)

    positive =
      for _ <- 1..3 do
        assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 99>>)
        assert {:ok, <<255, 252, 99>>} = TestPipeline.recv(wire)
        <<255, 252, 99>>
      end

    remote =
      for _ <- 1..3 do
        assert :ok = TestPipeline.send_bytes(wire, <<255, 251, 99>>)
        assert {:ok, <<255, 254, 99>>} = TestPipeline.recv(wire)
        <<255, 254, 99>>
      end

    assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 99, 255, 252, 99>>)
    assert :ok = TestWire.refute_bytes(wire, 200)
    refute_received {:alchemy_telnet, _, _, _}
    refute_received {:alchemy_mssp, :negotiated, _}

    %{
      replies: positive ++ remote,
      frames: [],
      options: Connection.info(TestPipeline.conn_pid(wire)).options
    }
  end

  defp open_refused(mssp?, overrides \\ []) do
    wire = TestWire.open(handlers(mssp?), overrides)

    if mssp? do
      assert {:ok, <<255, 251, 70>>} = TestWire.recv_exact(wire, 3)
      assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 70>>)
      assert_receive {:alchemy_mssp, :negotiated, {:dont, 70}}
      assert :ok = TestWire.refute_bytes(wire, 50)
    end

    wire
  end

  defp handlers(false) do
    [
      {AlchemyTelnet.Handler, notify: self()},
      {AlchemyCore.TestProtocol.Line, notify: self()}
    ]
  end

  defp handlers(true) do
    opts = TestWire.opts(TestStatus.start(3, 1_700_000_000))
    handlers(false) ++ [{@handler, opts}]
  end

  defp refute_sb70(replies) do
    Enum.each(replies, fn bin ->
      assert :binary.match(bin, <<255, 250, 70>>) == :nomatch
    end)
  end
end
