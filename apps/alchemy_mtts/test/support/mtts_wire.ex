defmodule AlchemyMtts.Wire do
  @moduledoc false
  import ExUnit.Assertions

  alias AlchemyCore.TestPipeline

  @handler Module.concat([AlchemyMtts, Handler])
  @flags Module.concat([AlchemyMtts, Flags])

  # An unowned option: core refuses `DO 99` with `WONT 99` and calls no handler.
  @marker_out <<255, 253, 99>>
  @marker_in <<255, 252, 99>>

  def handler, do: @handler
  def flags, do: @flags

  def do24, do: <<255, 253, 24>>
  def will24, do: <<255, 251, 24>>
  def wont24, do: <<255, 252, 24>>
  def send24, do: <<255, 250, 24, 1, 255, 240>>

  def is(payload),
    do:
      <<255, 250, 24, 0>> <>
        :binary.replace(payload, <<255>>, <<255, 255>>, [:global]) <> <<255, 240>>

  def max_sends do
    assert_loaded!(@handler)
    apply(@handler, :max_sends, [])
  end

  def assert_loaded!(module) do
    assert Code.ensure_loaded?(module), "#{inspect(module)} is not compiled"
  end

  @doc "Opens a connection without reading anything."
  def open_raw(overrides) do
    assert_loaded!(@handler)

    wire =
      TestPipeline.open(
        :test_transport,
        Keyword.put_new(overrides, :session, {AlchemyCore.TestSession, notify: self()})
      )

    {wire, TestPipeline.conn_pid(wire)}
  end

  @doc "Opens a connection and asserts the first bytes are exactly `IAC DO 24`."
  def open(overrides) do
    {wire, conn} = open_raw(overrides)
    recv_exactly(wire, do24())
    {wire, conn}
  end

  @doc "Sends `bytes` and asserts the server answers with exactly `expected`."
  def step(wire, bytes, expected) do
    assert :ok = TestPipeline.send_bytes(wire, bytes)
    recv_exactly(wire, expected)
  end

  @doc "Reads output chunks until `byte_size(expected)` bytes arrived, then compares."
  def recv_exactly(wire, expected, timeout \\ 1_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    assert collect(wire, byte_size(expected), deadline, <<>>) == expected
  end

  defp collect(wire, size, deadline, acc) when byte_size(acc) < size do
    remaining = max(deadline - System.monotonic_time(:millisecond), 1)

    result =
      try do
        TestPipeline.recv(wire, remaining)
      catch
        :exit, {:timeout, _} -> :timeout
      end

    case result do
      {:ok, bytes} -> collect(wire, size, deadline, acc <> bytes)
      other -> flunk("expected #{size} bytes, got #{inspect(acc)} then #{inspect(other)}")
    end
  end

  defp collect(_wire, _size, _deadline, acc), do: acc

  @doc """
  Waits `ms`, then proves nothing was written meanwhile: a core-refused marker
  must be the very next output. Unlike a timed-out recv, this leaves the
  transport's reader intact for later reads.
  """
  def assert_silent(wire, ms) do
    Process.sleep(ms)
    step(wire, @marker_out, @marker_in)
  end

  @doc "Sends a line and asserts it reaches the session as `expected_frame`."
  def assert_line(wire, conn, line, expected_frame \\ nil) do
    assert :ok = TestPipeline.send_bytes(wire, line <> "\r\n")
    frame = expected_frame || {:line, line}
    assert_receive {:session_frame, ^conn, ^frame}, 1_000
  end

  @doc "Returns the next session frame for `conn`."
  def next_frame(conn, timeout \\ 1_000) do
    assert_receive {:session_frame, ^conn, frame}, timeout
    frame
  end

  @doc "Drives `WILL 24` and the given `IS` payloads, each answered by `SEND`."
  def start_cycle(wire, payloads) do
    step(wire, will24(), send24())
    Enum.each(payloads, &step(wire, is(&1), send24()))
  end
end
