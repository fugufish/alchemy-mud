defmodule AlchemyGmcp.Wire do
  @moduledoc false
  import ExUnit.Assertions

  alias AlchemyCore.{Connection, TestPipeline, TestTransport}

  def will201, do: <<255, 251, 201>>
  def do201, do: <<255, 253, 201>>
  def dont201, do: <<255, 254, 201>>
  def wont201, do: <<255, 252, 201>>

  def sb(body), do: <<255, 250, 201>> <> double_iac(body) <> <<255, 240>>

  def double_iac(body), do: :binary.replace(body, <<255>>, <<255, 255>>, [:global])

  def handler, do: Module.concat([AlchemyGmcp, Handler])

  @doc "Opens a test-transport connection with only the GMCP handler, notifying the caller."
  def open(overrides \\ []) do
    defaults = [
      handlers: [{handler(), notify: self()}],
      session: {AlchemyCore.TestSession, notify: self()}
    ]

    TestPipeline.open(:test_transport, Keyword.merge(defaults, overrides))
  end

  @doc "Opens a connection, consumes the init `WILL 201`, and enables GMCP with `DO 201`."
  def open_enabled(overrides \\ []) do
    wire = open(overrides)
    enable(wire)
    wire
  end

  def enable(wire) do
    assert recv_exact(wire, will201()) == will201()
    send_bytes(wire, do201())
    assert local(wire, 201) == :yes
    wire
  end

  def send_bytes(wire, bytes), do: assert(:ok = TestPipeline.send_bytes(wire, bytes))

  def conn(wire), do: TestPipeline.conn_pid(wire)

  def local(wire, option), do: Connection.info(conn(wire)).options[option].local

  @doc """
  Reads one output chunk. A timed-out read keeps its reader pending, so bytes
  queued later are returned by the next call instead of being lost to the
  timed-out `GenServer.call`.
  """
  def recv(%{client: client}, timeout \\ 1_000) do
    key = {__MODULE__, :reader, client}
    task = Process.get(key) || Task.async(fn -> TestTransport.recv(client, :infinity) end)

    case Task.yield(task, timeout) do
      nil ->
        Process.put(key, task)
        :timeout

      {:ok, reply} ->
        Process.delete(key)
        reply

      {:exit, reason} ->
        Process.delete(key)
        {:exit, reason}
    end
  end

  @doc "Reads chunks until `byte_size(expected)` bytes arrived and returns them."
  def recv_exact(wire, expected), do: recv_exact(wire, byte_size(expected), <<>>)

  defp recv_exact(_wire, count, bytes) when byte_size(bytes) >= count, do: bytes

  defp recv_exact(wire, count, bytes) do
    case recv(wire) do
      {:ok, chunk} -> recv_exact(wire, count, bytes <> chunk)
      other -> flunk("expected #{count} bytes, got #{inspect(bytes)} then #{inspect(other)}")
    end
  end

  @doc "Asserts that no further bytes arrive within 200 ms."
  def no_bytes(wire), do: assert(recv(wire, 200) == :timeout)

  @doc "Receives the next GMCP session frame for the wire's connection."
  def gmcp_frame(wire) do
    conn = conn(wire)
    assert_receive {:session_frame, ^conn, {:gmcp, frame}}, 1_000
    frame
  end

  @doc "Asserts the last write produced no GMCP session frame."
  def no_gmcp_frame(wire) do
    conn = conn(wire)
    refute_received {:session_frame, ^conn, {:gmcp, _}}
  end
end
