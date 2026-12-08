defmodule AlchemyMccp.LifecycleTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog
  alias AlchemyCore.{Connection, TestPipeline, TestTransport}
  alias AlchemyMccp.{TestFinishGate, TestRaisingSession, TestStopSession, TestTextSession}
  @handler Module.concat([AlchemyMccp, Handler])

  @will <<255, 251, 86>>
  @wont <<255, 252, 86>>
  @do_ <<255, 253, 86>>
  @dont <<255, 254, 86>>
  @marker <<255, 250, 86, 255, 240>>

  describe "core finish hook" do
    @tag :core_finish
    test "S5 an outgoing transform is finished before the WONT and later bytes are raw" do
      wire =
        TestPipeline.open(:test_transport,
          handlers: [{TestFinishGate, notify: self()}],
          session: TestTextSession
        )

      conn = TestPipeline.conn_pid(wire)
      assert :ok = Connection.push(conn, {:text, "a"})
      assert {:ok, "a"} = TestPipeline.recv(wire)
      assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 210>>)
      assert {:ok, <<255, 251, 210>>} = TestPipeline.recv(wire)
      assert :ok = Connection.push(conn, {:text, "b"})
      assert {:ok, "[b]"} = TestPipeline.recv(wire)

      assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 210>>)
      assert {:ok, <<1, 2, 3>>} = TestPipeline.recv(wire)
      assert {:ok, <<255, 252, 210>>} = TestPipeline.recv(wire)
      assert_receive {:finished, 1}, 1_000

      assert :ok = Connection.push(conn, {:text, "c"})
      assert {:ok, "c"} = TestPipeline.recv(wire)
      assert :ok = TestPipeline.send_bytes(wire, "bye\r\n")
      assert {:ok, "bye"} = TestPipeline.recv(wire)
      assert :ok = TestPipeline.await_closed(wire)
      assert :ok = TestTransport.close(wire.client)
      refute_receive {:finished, _}, 200
    end

    @tag :core_finish
    test "S5 every teardown path finishes an installed transform exactly once" do
      # (1) graceful session stop delivers the trailer
      {wire, conn, ref} = activate_gate(session: TestStopSession)
      assert :ok = TestPipeline.send_bytes(wire, "bye\r\n")
      assert {:ok, bytes} = TestPipeline.recv(wire)
      assert :binary.match(bytes, <<1, 2, 3>>) != :nomatch
      assert_down(conn, ref)
      assert_finished_once()

      # (2) peer close releases without a trailer on the wire
      {wire, conn, ref} = activate_gate()
      assert :ok = TestTransport.close(wire.client)
      assert_down(conn, ref)
      assert_finished_once()
      assert {:error, :closed} = TestPipeline.recv(wire, 200)

      # (3) transport error releases without a trailer on the wire
      {wire, conn, ref} = activate_gate()
      send(conn, {:alchemy_transport, :sys.get_state(conn).handle.ref, {:error, :econnreset}})
      assert_down(conn, ref)
      assert_finished_once()
      assert {:error, :closed} = TestPipeline.recv(wire, 200)

      # (4) output overflow releases; the trailer is not required on the wire
      {wire, conn, ref} = activate_gate(max_output_queue_bytes: 32_768)
      :ok = TestTransport.stall(wire.client)
      assert {:error, :slow_client} = push_until_slow(conn, 64)
      assert_down(conn, ref)
      assert_finished_once()

      # (5) a raising session terminate still releases the transform
      {wire, conn, ref} = activate_gate(session: TestRaisingSession)

      capture_log(fn ->
        assert :ok = TestTransport.close(wire.client)
        assert_down(conn, ref)
      end)

      assert_finished_once()
    end
  end

  test "S5a DONT on an active stream sends the finish trailer, then raw WONT, then raw output" do
    {wire, conn} = activate_mccp()
    twin = twin_open()
    assert :ok = Connection.push(conn, {:text, "ok"})
    assert {:ok, sync} = TestPipeline.recv(wire)
    assert sync == twin_sync(twin, "ok")

    assert :ok = TestPipeline.send_bytes(wire, @dont)
    assert {:ok, trailer} = TestPipeline.recv(wire)
    assert trailer == twin_finish(twin)
    assert {:ok, @wont} = TestPipeline.recv(wire)

    inflater = inflate_open()
    assert inflate(inflater, sync) == "ok"
    assert inflate(inflater, trailer) == ""
    assert :ok = :zlib.inflateEnd(inflater)

    assert :ok = Connection.push(conn, {:text, "raw"})
    assert {:ok, "raw"} = TestPipeline.recv(wire)
  end

  test "S5b DONT with no body output still ends a valid stream before the raw WONT" do
    {wire, _conn} = activate_mccp()
    twin = twin_open()

    assert :ok = TestPipeline.send_bytes(wire, @dont)
    assert {:ok, trailer} = TestPipeline.recv(wire)
    assert trailer == twin_finish(twin)
    inflater = inflate_open()
    assert inflate(inflater, trailer) == ""
    assert :ok = :zlib.inflateEnd(inflater)
    assert {:ok, @wont} = TestPipeline.recv(wire)
  end

  test "S5c a graceful session stop flushes, finishes the stream, then closes" do
    {wire, conn} = activate_mccp(TestTextSession)
    twin = twin_open()
    assert :ok = Connection.push(conn, {:text, "ok"})

    log =
      capture_log(fn ->
        assert {:ok, ok} = TestPipeline.recv(wire)
        assert ok == twin_sync(twin, "ok")
        assert :ok = TestPipeline.send_bytes(wire, "bye\r\n")
        assert {:ok, bye} = TestPipeline.recv(wire)
        assert bye == twin_sync(twin, "bye")
        assert {:ok, trailer} = TestPipeline.recv(wire)
        assert trailer == twin_finish(twin)

        inflater = inflate_open()
        assert inflate(inflater, ok <> bye <> trailer) == "okbye"
        assert :ok = :zlib.inflateEnd(inflater)
        assert :ok = TestPipeline.await_closed(wire)
      end)

    refute log =~ "not_initialized"
  end

  test "S5d peer close leaves a valid unfinished prefix and releases the stream" do
    {wire, conn} = activate_mccp()
    ref = Process.monitor(conn)
    assert :ok = Connection.push(conn, {:text, "ok"})
    assert {:ok, sync} = TestPipeline.recv(wire)

    log =
      capture_log(fn ->
        assert :ok = TestTransport.close(wire.client)
        assert_down(conn, ref)
      end)

    inflater = inflate_open()
    assert inflate(inflater, sync) == "ok"
    assert catch_error(:zlib.inflateEnd(inflater)) == :data_error
    refute log =~ "not_initialized"
  end

  test "S5e a fresh DO after a finished DONT starts a new marker and a new stream" do
    {wire, conn} = activate_mccp()
    assert :ok = TestPipeline.send_bytes(wire, @dont)
    assert {:ok, old_trailer} = TestPipeline.recv(wire)
    assert {:ok, @wont} = TestPipeline.recv(wire)

    assert :ok = TestPipeline.send_bytes(wire, @do_)
    assert {:ok, @will} = TestPipeline.recv(wire)
    assert {:ok, @marker} = TestPipeline.recv(wire)

    twin = twin_open()
    assert :ok = Connection.push(conn, {:text, "Z"})
    assert {:ok, fresh} = TestPipeline.recv(wire)
    assert fresh == twin_sync(twin, "Z")
    refute :binary.longest_common_prefix([old_trailer, fresh]) == byte_size(old_trailer)
    assert inflate(inflate_open(), fresh) == "Z"
  end

  defp activate_gate(overrides \\ []) do
    options = [handlers: [{TestFinishGate, notify: self()}], session: TestTextSession]
    wire = TestPipeline.open(:test_transport, Keyword.merge(options, overrides))
    conn = TestPipeline.conn_pid(wire)
    ref = Process.monitor(conn)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 210>>)
    assert {:ok, <<255, 251, 210>>} = TestPipeline.recv(wire)
    {wire, conn, ref}
  end

  defp activate_mccp(session \\ {AlchemyCore.TestSession, notify: self()}) do
    wire =
      TestPipeline.open(:test_transport,
        handlers: [{@handler, notify: self()}],
        session: session
      )

    conn = TestPipeline.conn_pid(wire)
    assert {:ok, @will} = TestPipeline.recv(wire)
    assert :ok = TestPipeline.send_bytes(wire, @do_)
    assert {:ok, @marker} = TestPipeline.recv(wire)
    {wire, conn}
  end

  defp assert_down(conn, ref), do: assert_receive({:DOWN, ^ref, :process, ^conn, _}, 1_000)

  defp assert_finished_once do
    assert_receive {:finished, 1}, 1_000
    refute_receive {:finished, _}, 200
  end

  defp push_until_slow(conn, limit) do
    Enum.reduce_while(1..limit, :ok, fn _, _ ->
      case Connection.push(conn, {:text, :binary.copy("A", 16_384)}) do
        :ok -> {:cont, :ok}
        result -> {:halt, result}
      end
    end)
  end

  defp twin_open do
    z = :zlib.open()
    :ok = :zlib.deflateInit(z)
    z
  end

  defp twin_sync(z, plain), do: IO.iodata_to_binary(:zlib.deflate(z, plain, :sync))
  defp twin_finish(z), do: IO.iodata_to_binary(:zlib.deflate(z, [], :finish))

  defp inflate_open do
    z = :zlib.open()
    :ok = :zlib.inflateInit(z)
    z
  end

  defp inflate(z, bytes), do: IO.iodata_to_binary(:zlib.inflate(z, bytes))
end
