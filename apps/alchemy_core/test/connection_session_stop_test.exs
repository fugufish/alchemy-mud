defmodule AlchemyCore.ConnectionSessionStopTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.TestPipeline, as: Pipeline
  alias AlchemyCore.TestTransport

  defmodule StopSession do
    @behaviour Alchemy.Session

    @impl true
    def init(_context, opts), do: {:ok, opts, []}

    @impl true
    def handle_frame({:line, "quit"}, opts), do: {:stop, :normal, opts, [{:text, "bye\n"}]}

    def handle_frame(frame, opts) do
      if opts[:notify], do: send(opts[:notify], {:session_frame, frame})
      {:ok, opts, []}
    end
  end

  defmodule InitStopSession do
    @behaviour Alchemy.Session

    # Linking lets a test that traps exits observe the exit reason even when
    # the connection stops before the test could monitor it.
    @impl true
    def init(_context, opts) do
      Process.link(opts[:test])
      {:stop, :normal, [{:text, "full\n"}]}
    end

    @impl true
    def handle_frame(_frame, opts), do: {:ok, opts, []}
  end

  test "a session init stop flushes its final message, then closes normally" do
    Process.flag(:trap_exit, true)

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        wire =
          Pipeline.open(:test_transport, handlers: [], session: {InitStopSession, test: self()})

        conn = Pipeline.conn_pid(wire)

        assert {:ok, "full\r\n"} = Pipeline.recv(wire, 500)
        assert :ok = Pipeline.await_closed(wire, 500)
        assert_receive {:EXIT, ^conn, :normal}, 500
      end)

    refute log =~ "terminating"
  end

  test "a session stop acks the chunk, flushes its final message, then closes" do
    wire = Pipeline.open(:test_transport, handlers: [], session: StopSession)
    conn = Pipeline.conn_pid(wire)
    ref = Process.monitor(conn)

    assert {:ok, :ok} = bounded(fn -> Pipeline.send_bytes(wire, "quit\r\n") end)
    assert {:ok, "bye\r\n"} = Pipeline.recv(wire, 500)
    assert :ok = Pipeline.await_closed(wire, 500)
    assert_receive {:DOWN, ^ref, :process, ^conn, :normal}, 500
  end

  test "chunks arriving while final output drains are acked and discarded" do
    wire =
      Pipeline.open(:test_transport, handlers: [], session: {StopSession, notify: self()})

    conn = Pipeline.conn_pid(wire)
    :ok = TestTransport.stall(wire.client)

    assert {:ok, :ok} = bounded(fn -> Pipeline.send_bytes(wire, "quit\r\n") end)
    assert {:ok, :ok} = bounded(fn -> Pipeline.send_bytes(wire, "late\r\n") end)
    refute_receive {:session_frame, _}, 100
    assert Process.alive?(conn)
  end

  defp bounded(fun) do
    task = Task.async(fun)
    Task.yield(task, 500) || Task.shutdown(task, :brutal_kill)
  end
end
