defmodule AlchemyCore.HookTest.Flusher do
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

  # No @impl: the callback is optional and may not exist in the behaviour yet.
  def flush(_s), do: [{:tag, :flushed}]
end

defmodule AlchemyCore.HandlerFlushOnIdleTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureLog
  alias AlchemyCore.HookTest.Flusher
  alias AlchemyCore.TestPipeline

  defp open(handlers) do
    wire =
      TestPipeline.open(:test_transport,
        handlers: handlers,
        session: {AlchemyCore.TestSession, notify: self()},
        idle_timeout_ms: 200
      )

    conn = TestPipeline.conn_pid(wire)
    {wire, conn, Process.monitor(conn)}
  end

  test "S19a flush/1 frames reach the session before the idle stop" do
    {wire, conn, ref} = open([{Flusher, []}])

    receive do
      {:session_frame, ^conn, frame} ->
        assert frame == {:tag, :flushed}
        assert_receive {:DOWN, ^ref, :process, ^conn, :normal}, 1_000
        assert :ok = TestPipeline.await_closed(wire)

      {:DOWN, ^ref, :process, ^conn, reason} ->
        flunk("connection stopped (#{inspect(reason)}) without delivering the flushed frame")
    after
      1_500 -> flunk("no flushed frame and no idle stop")
    end
  end

  test "S19b a handler without flush/1 stops on idle exactly as before" do
    log =
      capture_log(fn ->
        {wire, conn, ref} = open([{AlchemyCore.TestProtocol.Line, notify: nil}])
        assert_receive {:DOWN, ^ref, :process, ^conn, :normal}, 1_500
        assert :ok = TestPipeline.await_closed(wire)
        refute_received {:session_frame, ^conn, _}
      end)

    refute log =~ "[error]"
  end
end
