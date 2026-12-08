defmodule AlchemyCore.HookTest.PassOuts do
  @behaviour Alchemy.Protocol.Handler
  @impl true
  def options, do: []
  @impl true
  def init(opts), do: {:ok, opts, []}
  @impl true
  def negotiate(_event, s), do: {:ok, s, []}
  @impl true
  def decode({:line, _}, s), do: {:pass, [{:probe_a, 1}], [{:will, 210}], s}
  def decode(_event, s), do: {:pass, s}
  @impl true
  def encode(_, _), do: :pass
end

defmodule AlchemyCore.HookTest.Owner210 do
  @behaviour Alchemy.Protocol.Handler
  @impl true
  def options, do: [210]
  @impl true
  def init(opts), do: {:ok, opts, []}
  @impl true
  def negotiate(event, s) do
    if s[:notify], do: send(s[:notify], {:owner210, event})
    {:ok, s, []}
  end

  @impl true
  def decode(_event, s), do: {:pass, s}
  @impl true
  def encode(_, _), do: :pass
end

defmodule AlchemyCore.HookTest.PassTag do
  @behaviour Alchemy.Protocol.Handler
  @impl true
  def options, do: []
  @impl true
  def init(opts), do: {:ok, opts, []}
  @impl true
  def negotiate(_event, s), do: {:ok, s, []}
  @impl true
  def decode({:line, _}, s), do: {:pass, [{:tag, s[:tag]}], [], s}
  def decode(_event, s), do: {:pass, s}
  @impl true
  def encode(_, _), do: :pass
end

defmodule AlchemyCore.HookTest.ClaimTag do
  @behaviour Alchemy.Protocol.Handler
  @impl true
  def options, do: []
  @impl true
  def init(opts), do: {:ok, opts, []}
  @impl true
  def negotiate(_event, s), do: {:ok, s, []}
  @impl true
  def decode({:line, _}, s), do: {:frames, [{:tag, s[:tag]}], s}
  def decode(_event, s), do: {:pass, s}
  @impl true
  def encode(_, _), do: :pass
end

defmodule AlchemyCore.HookTest.ClaimOuts do
  @behaviour Alchemy.Protocol.Handler
  @impl true
  def options, do: []
  @impl true
  def init(opts), do: {:ok, opts, []}
  @impl true
  def negotiate(_event, s), do: {:ok, s, []}
  @impl true
  def decode({:line, _}, s),
    do: {:frames, [{:claimed, 1}], [{:subnegotiation, 211, <<1>>}], s}

  def decode(_event, s), do: {:pass, s}
  @impl true
  def encode(_, _), do: :pass
end

defmodule AlchemyCore.HookTest.PlainPass do
  @behaviour Alchemy.Protocol.Handler
  @impl true
  def options, do: []
  @impl true
  def init(opts), do: {:ok, opts, []}
  @impl true
  def negotiate(_event, s), do: {:ok, s, []}
  @impl true
  def decode(_event, s), do: {:pass, s}
  @impl true
  def encode(_, _), do: :pass
end

defmodule AlchemyCore.HookTest.Spy do
  @behaviour Alchemy.Protocol.Handler
  @impl true
  def options, do: []
  @impl true
  def init(opts), do: {:ok, opts, []}
  @impl true
  def negotiate(event, s) do
    send(s[:notify], {:spy, :negotiate, event})
    {:ok, s, []}
  end

  @impl true
  def decode(event, s) do
    send(s[:notify], {:spy, :decode, event})
    {:pass, s}
  end

  @impl true
  def encode(_, _), do: :pass
end

defmodule AlchemyCore.HandlerDecodePassFramesTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.{Connection, TestPipeline}
  alias AlchemyCore.HookTest.{ClaimOuts, ClaimTag, Owner210, PassOuts, PassTag, PlainPass, Spy}

  defp open(handlers) do
    wire =
      TestPipeline.open(:test_transport,
        handlers: handlers,
        session: {AlchemyCore.TestSession, notify: self()}
      )

    {wire, TestPipeline.conn_pid(wire)}
  end

  defp frames(conn, n) do
    for _ <- 1..n do
      assert_receive {:session_frame, ^conn, frame}, 1_000
      frame
    end
  end

  defp recv_bytes(wire, expected, bytes \\ <<>>) do
    if byte_size(bytes) >= byte_size(expected) do
      bytes
    else
      assert {:ok, chunk} = TestPipeline.recv(wire)
      recv_bytes(wire, expected, bytes <> chunk)
    end
  end

  describe "pass with frames and outs" do
    test "S15 outs are applied before the next event of the same chunk" do
      {wire, conn} = open([{PassOuts, []}, {Owner210, notify: self()}])

      assert :ok = TestPipeline.send_bytes(wire, "hi\r\n" <> <<255, 253, 210>>)
      assert frames(conn, 2) == [{:probe_a, 1}, {:line, "hi"}]
      assert {:ok, <<255, 251, 210>>} = TestPipeline.recv(wire)
      assert {:timeout, _} = catch_exit(TestPipeline.recv(wire, 200))
      assert_receive {:owner210, {:do, 210}}
      assert Connection.info(conn).options[210].local == :yes
    end
  end

  test "claiming with outs keeps earlier outs ahead, delivers frames, and stops later handlers" do
    {wire, conn} =
      open([{PassOuts, []}, {ClaimOuts, []}, {Spy, notify: self()}])

    assert :ok = TestPipeline.send_bytes(wire, "hi\r\n" <> <<255, 253, 99>>)
    assert frames(conn, 2) == [{:probe_a, 1}, {:claimed, 1}]

    assert recv_bytes(wire, <<255, 251, 210, 255, 250, 211, 1, 255, 240, 255, 252, 99>>) ==
             <<255, 251, 210, 255, 250, 211, 1, 255, 240, 255, 252, 99>>

    refute_received {:spy, :decode, {:line, _}}
  end

  describe "pass never claims" do
    test "S16a a later handler still claims the event" do
      {wire, conn} =
        open([{PassTag, tag: :first}, {ClaimTag, tag: :second}, {Spy, notify: self()}])

      assert :ok = TestPipeline.send_bytes(wire, "hi\r\n")
      assert frames(conn, 2) == [{:tag, :first}, {:tag, :second}]
      refute_received {:session_frame, ^conn, _}
      refute_received {:spy, _, _}
    end

    test "S16b the default line frame is appended when everyone passes" do
      {wire, conn} = open([{PassTag, tag: :first}, {PlainPass, []}, {PlainPass, []}])

      assert :ok = TestPipeline.send_bytes(wire, "hi\r\n")
      assert frames(conn, 2) == [{:tag, :first}, {:line, "hi"}]
      refute_received {:session_frame, ^conn, _}
    end

    test "S16c prepended frames keep handler order" do
      {wire, conn} = open([{PassTag, tag: :a}, {PassTag, tag: :b}])

      assert :ok = TestPipeline.send_bytes(wire, "hi\r\n")
      assert frames(conn, 3) == [{:tag, :a}, {:tag, :b}, {:line, "hi"}]
      refute_received {:session_frame, ^conn, _}
    end
  end
end
