defmodule AlchemyCore.TestPipeline do
  @moduledoc false
  import ExUnit.Assertions

  alias AlchemyCore.TestProtocol.Line
  alias AlchemyCore.TestTransport

  @defaults [
    handlers: [{Line, notify: nil}],
    session: AlchemyCore.TestSession,
    max_frame_bytes: 1_024,
    oversize_policy: :truncate,
    max_output_queue_bytes: 65_536,
    idle_timeout_ms: 10_000,
    negotiation_timeout_ms: 5_000
  ]

  def options(overrides \\ []) do
    Keyword.merge(@defaults, overrides)
  end

  def open(:test_transport, overrides) do
    opts = options(overrides)
    client = TestTransport.connect(opts)
    %{driver: :test_transport, client: client, conn: TestTransport.conn_pid(client)}
  end

  def open(:tcp, overrides) do
    opts = options(overrides)
    name = :"test_tcp_listener_#{System.unique_integer([:positive])}"

    listener =
      ExUnit.Callbacks.start_supervised!(%{
        id: name,
        start:
          {AlchemyCore.TcpListener, :start_link,
           [[name: name, port: 0, transport_options: [send_timeout: 30_000], connection: opts]]}
      })

    {:ok, port} = apply(AlchemyCore.TcpListener, :port, [listener])

    {:ok, socket} =
      :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false, nodelay: true], 1_000)

    %{driver: :tcp, client: socket, listener: listener}
  end

  def connect_to(%{driver: :tcp, listener: listener}) do
    {:ok, port} = apply(AlchemyCore.TcpListener, :port, [listener])

    {:ok, socket} =
      :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false, nodelay: true], 1_000)

    %{driver: :tcp, client: socket, listener: listener}
  end

  def send_bytes(%{driver: :test_transport, client: client}, bytes),
    do: TestTransport.write(client, bytes)

  def send_bytes(%{driver: :tcp, client: socket}, bytes),
    do: :gen_tcp.send(socket, bytes)

  def recv(wire, timeout \\ 1_000)

  def recv(%{driver: :test_transport, client: client}, timeout),
    do: TestTransport.recv(client, timeout)

  def recv(%{driver: :tcp, client: socket}, timeout),
    do: :gen_tcp.recv(socket, 0, timeout)

  def await_closed(wire, timeout \\ 1_000)

  def await_closed(%{driver: :test_transport, client: client}, timeout),
    do: TestTransport.await_closed(client, timeout)

  def await_closed(%{driver: :tcp, client: socket}, timeout),
    do: drain_until_closed(socket, System.monotonic_time(:millisecond) + timeout)

  def close(%{driver: :test_transport, client: client}), do: TestTransport.close(client)
  def close(%{driver: :tcp, client: socket}), do: :gen_tcp.close(socket)

  def conn_pid(%{driver: :test_transport, conn: conn}), do: conn

  # Only the session whose peer is this client's socket counts: other local
  # processes may connect to the ephemeral listener port during a test.
  def conn_pid(%{driver: :tcp, client: socket}) do
    {:ok, peer} = :inet.sockname(socket)

    receive do
      {:session_started, conn, ^peer} -> conn
    after
      1_000 -> flunk("session did not start")
    end
  end

  def s3(driver) do
    wire =
      open(driver,
        handlers: [{Line, notify: self()}],
        session: {AlchemyCore.TestSession, notify: self()}
      )

    conn = conn_pid(wire)
    assert :ok = send_bytes(wire, "hello\r\n")
    assert_receive {:session_frame, ^conn, {:test_line, "hello"}}, 1_000
    close(wire)

    echo = open(driver, session: AlchemyCore.TestEchoSession)
    assert :ok = send_bytes(echo, "hello\r\n")
    assert {:ok, "<<hello>>\r\n"} = recv(echo)
    close(echo)
  end

  def s4(driver) do
    wire = open(driver, handlers: [{Line, notify: self()}])

    Enum.each([<<255>>, <<253>>, <<230>>], fn byte ->
      assert :ok = send_bytes(wire, byte)
      if driver == :tcp, do: Process.sleep(10)
    end)

    assert_receive {:negotiated, {:do, 230}}, 1_000
    assert {:ok, <<255, 251, 230>>} = recv(wire)
    close(wire)

    control = open(driver, handlers: [{Line, notify: self()}])
    assert :ok = send_bytes(control, <<255, 253, 230>>)
    assert_receive {:negotiated, {:do, 230}}, 1_000
    assert {:ok, <<255, 251, 230>>} = recv(control)
    close(control)
  end

  def s5(driver) do
    wire = open(driver, session: {AlchemyCore.TestSession, notify: self()})
    conn = conn_pid(wire)

    Enum.each(["hel", "lo\r", "\n"], fn chunk ->
      assert :ok = send_bytes(wire, chunk)
      if driver == :tcp, do: Process.sleep(10)
    end)

    assert_receive {:session_frame, ^conn, {:test_line, "hello"}}, 1_000
    refute_receive {:session_frame, ^conn, _}, 200
    close(wire)

    control = open(driver, session: {AlchemyCore.TestSession, notify: self()})
    control_conn = conn_pid(control)
    assert :ok = send_bytes(control, "hello\r\n")
    assert_receive {:session_frame, ^control_conn, {:test_line, "hello"}}, 1_000
    close(control)
  end

  def s6(driver) do
    wire =
      open(driver,
        handlers: [{Line, notify: self()}],
        session: {AlchemyCore.TestSession, notify: self()}
      )

    conn = conn_pid(wire)

    Enum.each(["ab", <<255>>, <<255>>, "cd\r\n"], fn chunk ->
      assert :ok = send_bytes(wire, chunk)
      if driver == :tcp, do: Process.sleep(10)
    end)

    assert_receive {:session_frame, ^conn, {:test_line, <<"ab", 255, "cd">>}}, 1_000
    refute_receive {:negotiated, _}, 200
    close(wire)

    control = open(driver, session: {AlchemyCore.TestSession, notify: self()})
    control_conn = conn_pid(control)
    assert :ok = send_bytes(control, ["ab", <<255, 255>>, "cd\r\n"])
    assert_receive {:session_frame, ^control_conn, {:test_line, <<"ab", 255, "cd">>}}, 1_000
    close(control)
  end

  def s7(driver) do
    wire =
      open(driver, oversize_policy: :truncate, session: {AlchemyCore.TestSession, notify: self()})

    conn = conn_pid(wire)
    stream(wire, conn, :truncate)
    assert :ok = send_bytes(wire, "\r\n")
    assert_receive {:session_frame, ^conn, {:test_line, truncated}}, 1_000
    assert byte_size(truncated) == 1_024
    assert truncated == :binary.copy("A", 1_024)
    assert :ok = send_bytes(wire, "still here\r\n")
    assert_receive {:session_frame, ^conn, {:test_line, "still here"}}, 1_000
    close(wire)
  end

  def s8(driver) do
    wire =
      open(driver,
        oversize_policy: :disconnect,
        session: {AlchemyCore.TestSession, notify: self()}
      )

    conn = conn_pid(wire)
    stream(wire, conn, :disconnect)
    assert_closed(wire)
  end

  def s11(driver) do
    wire = open(driver, idle_timeout_ms: 300)
    started = System.monotonic_time(:millisecond)
    assert_closed(wire, 1_300)
    elapsed = System.monotonic_time(:millisecond) - started
    assert elapsed >= 250 and elapsed <= 1_300
  end

  def assert_closed(wire, timeout \\ 1_000) do
    case await_closed(wire, timeout) do
      :ok -> :ok
      {:error, :closed} -> :ok
      {:error, :tcp_closed} -> :ok
      other -> flunk("expected closed connection, got #{inspect(other)}")
    end
  end

  defp stream(wire, conn, policy) do
    chunk = :binary.copy("A", 8_192)

    Enum.reduce_while(1..128, :ok, fn _, _ ->
      if policy == :disconnect and not Process.alive?(conn) do
        {:halt, :closed}
      else
        result = send_bytes(wire, chunk)
        if policy == :truncate, do: assert(result == :ok)
        sample_memory(conn)

        case result do
          :ok -> {:cont, :ok}
          {:error, _} when policy == :disconnect -> {:halt, :closed}
        end
      end
    end)
  end

  defp sample_memory(conn) do
    if Process.alive?(conn) do
      :erlang.garbage_collect(conn)

      case :erlang.process_info(conn, [:memory, :binary]) do
        [memory: memory, binary: binaries] ->
          retained = Enum.reduce(binaries, 0, fn {_, size, _}, acc -> acc + size end)
          # TCP recv size is set by Thousand Island, not the client's 8 KiB writes.
          # An in-flight chunk can be larger; retaining the 1 MiB stream still fails.
          assert retained <= 64 * 1_024
          assert memory < 512 * 1_024

        :undefined ->
          :ok
      end
    end
  end

  defp drain_until_closed(socket, deadline) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    if remaining == 0 do
      {:error, :timeout}
    else
      case :gen_tcp.recv(socket, 0, remaining) do
        {:ok, _bytes} -> drain_until_closed(socket, deadline)
        result -> result
      end
    end
  end
end
