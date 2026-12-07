defmodule AlchemyTelnet.CoreRegressionTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.TestPipeline
  @handler Module.concat([AlchemyTelnet, Handler])
  defp open(overrides \\ []) do
    options = [
      handlers: [
        {@handler, notify: self()},
        {AlchemyCore.TestProtocol.Line, notify: self()},
        {AlchemyTelnet.TestSibling, notify: self()}
      ],
      session: {AlchemyCore.TestSession, notify: self()}
    ]

    TestPipeline.open(:test_transport, Keyword.merge(options, overrides))
  end

  test "S9 split option and sibling subnegotiation match unsplit control" do
    assert apply(@handler, :options, []) == [0, 3, 6]
    split = open()
    control = open()
    bytes = <<255, 253, 0, 255, 250, 201, "a", 255, 255, "b", 255, 240>>
    for <<byte <- bytes>>, do: assert(:ok = TestPipeline.send_bytes(split, <<byte>>))
    assert :ok = TestPipeline.send_bytes(control, bytes)
    assert {:ok, <<255, 251, 0>>} = TestPipeline.recv(split)
    assert {:ok, <<255, 251, 0>>} = TestPipeline.recv(control)
    assert {:timeout, _} = catch_exit(TestPipeline.recv(split, 200))
    assert {:timeout, _} = catch_exit(TestPipeline.recv(control, 200))
    split_conn = TestPipeline.conn_pid(split)
    control_conn = TestPipeline.conn_pid(control)
    assert_receive {:session_frame, ^split_conn, {:sibling_sb, <<"a", 255, "b">>}}
    assert_receive {:session_frame, ^control_conn, {:sibling_sb, <<"a", 255, "b">>}}
    assert_receive {:alchemy_telnet, :negotiated, {:do, 0}, {:yes, :empty}}
    assert_receive {:alchemy_telnet, :negotiated, {:do, 0}, {:yes, :empty}}
    refute_received {:alchemy_telnet, _, _, _}
  end

  test "S9 escaped IAC IAC in data reaches the line frame as one byte" do
    assert apply(@handler, :options, []) == [0, 3, 6]
    wire = open()
    conn = TestPipeline.conn_pid(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<"x", 255, 255, "y\r\n">>)
    assert_receive {:session_frame, ^conn, {:test_line, <<"x", 255, "y">>}}
  end

  test "S9 oversized sibling subnegotiation truncates and next line survives" do
    assert apply(@handler, :options, []) == [0, 3, 6]
    wire = open(max_frame_bytes: 1_024, oversize_policy: :truncate)
    conn = TestPipeline.conn_pid(wire)

    assert :ok =
             TestPipeline.send_bytes(wire, [
               <<255, 250, 201>>,
               :binary.copy("A", 4_096),
               <<255, 240>>
             ])

    assert_receive {:session_frame, ^conn, {:sibling_sb, payload}}
    assert byte_size(payload) == 1_024
    assert payload == :binary.copy("A", 1_024)
    refute_receive {:session_frame, ^conn, {:sibling_sb, _}}, 200
    assert :ok = TestPipeline.send_bytes(wire, "still here\r\n")
    assert_receive {:session_frame, ^conn, {:test_line, "still here"}}
  end

  test "S9 each unowned positive verb is refused and negative verbs are silent" do
    assert apply(@handler, :options, []) == [0, 3, 6]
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
    refute_received {:alchemy_telnet, _, _, _}
  end
end
