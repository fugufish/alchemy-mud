defmodule AlchemyCore.HookTest.Legacy do
  @behaviour Alchemy.Protocol.Handler
  @impl true
  def options, do: [98]
  @impl true
  def init(opts), do: {:ok, opts, []}
  @impl true
  def negotiate(event, s) do
    if s[:notify], do: send(s[:notify], {:legacy, :negotiated, event})
    {:ok, s, if(event == {:do, 98}, do: [{:will, 98}], else: [])}
  end

  @impl true
  def decode({:subnegotiation, 98, bin}, s), do: {:frames, [{:legacy_sb, byte_size(bin)}], s}
  def decode(_event, s), do: {:pass, s}
  @impl true
  def encode(_, _), do: :pass
end

defmodule AlchemyCore.HandlerDecodeBackwardCompatTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.HookTest.Legacy
  alias AlchemyCore.TestPipeline
  alias AlchemyCore.TestProtocol.Line

  # Expected bytes and frames were captured against core before the
  # {:pass, frames, outs, state} / {:ok, state, outs, frames} / flush/1 hook.

  defp open do
    wire =
      TestPipeline.open(:test_transport,
        handlers: [{Legacy, notify: self()}, {Line, notify: self()}],
        session: {AlchemyCore.TestSession, notify: self()}
      )

    {wire, TestPipeline.conn_pid(wire)}
  end

  defp assert_no_output(wire),
    do: assert({:timeout, _} = catch_exit(TestPipeline.recv(wire, 200)))

  test "S17 split writes reassemble one line" do
    {wire, conn} = open()

    for <<byte <- "hello\r\n">>, do: assert(:ok = TestPipeline.send_bytes(wire, <<byte>>))

    assert_receive {:session_frame, ^conn, {:test_line, "hello"}}
    refute_receive {:session_frame, ^conn, _}, 100
    assert_no_output(wire)
  end

  test "S17 IAC IAC in data is one 255 byte" do
    {wire, conn} = open()

    assert :ok = TestPipeline.send_bytes(wire, <<"x", 255, 255, "y\r\n">>)
    assert_receive {:session_frame, ^conn, {:test_line, <<"x", 255, "y">>}}
    refute_receive {:session_frame, ^conn, _}, 100
    assert_no_output(wire)
  end

  test "S17 an oversized SB is truncated and the connection stays open" do
    {wire, conn} = open()

    body = :binary.copy("a", 4_096)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 250, 98>> <> body <> <<255, 240>>)
    assert_receive {:session_frame, ^conn, {:legacy_sb, 1_024}}
    assert :ok = TestPipeline.send_bytes(wire, "after\r\n")
    assert_receive {:session_frame, ^conn, {:test_line, "after"}}
    refute_receive {:session_frame, ^conn, _}, 100
    assert_no_output(wire)
  end

  test "S17 unowned options are refused and owned ones answered" do
    {wire, conn} = open()

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 99>>)
    assert {:ok, <<255, 252, 99>>} = TestPipeline.recv(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 251, 99>>)
    assert {:ok, <<255, 254, 99>>} = TestPipeline.recv(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 98>>)
    assert {:ok, <<255, 251, 98>>} = TestPipeline.recv(wire)
    assert_receive {:legacy, :negotiated, {:do, 98}}
    refute_received {:legacy, :negotiated, {_, 99}}
    refute_received {:session_frame, ^conn, _}
    assert_no_output(wire)
    assert AlchemyCore.Connection.info(conn).options[98].local == :yes
  end
end
