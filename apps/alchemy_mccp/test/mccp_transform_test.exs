defmodule AlchemyMccp.TransformTest do
  use ExUnit.Case, async: false
  alias AlchemyCore.{Connection, TestPipeline}
  @handler Module.concat([AlchemyMccp, Handler])
  @deflate Module.concat([AlchemyMccp, Deflate])

  @will <<255, 251, 86>>
  @do_ <<255, 253, 86>>
  @marker <<255, 250, 86, 255, 240>>

  setup do
    on_exit(fn -> :erlang.trace_pattern({:zlib, :_, :_}, false, [:local]) end)
    :ok
  end

  defp open(handlers) do
    TestPipeline.open(:test_transport,
      handlers: handlers,
      session: {AlchemyCore.TestSession, notify: self()}
    )
  end

  test "S3 output before acceptance and the marker are raw; output after the marker is zlib" do
    wire = open([{@handler, notify: self()}])
    conn = TestPipeline.conn_pid(wire)
    assert {:ok, @will} = TestPipeline.recv(wire)

    assert :ok = Connection.push(conn, {:text, "before\n"})
    assert {:ok, "before\r\n"} = TestPipeline.recv(wire)

    assert :ok = TestPipeline.send_bytes(wire, @do_)
    assert {:ok, marker} = TestPipeline.recv(wire)
    assert marker == @marker

    twin = twin_open()
    assert :ok = Connection.push(conn, {:text, "after\n"})
    assert {:ok, compressed} = TestPipeline.recv(wire)
    assert compressed == twin_sync(twin, "after\r\n")
    assert <<120, 156, _::binary>> = compressed
    refute :binary.longest_common_prefix([marker, compressed]) == byte_size(marker)

    inflater = inflate_open()
    assert inflate(inflater, compressed) == "after\r\n"
  end

  test "S4 every write is sync-flushed on one stream and inflates incrementally" do
    wire = open([AlchemyTelnet.Handler, {@handler, notify: self()}])
    conn = TestPipeline.conn_pid(wire)
    assert {:ok, @will} = TestPipeline.recv(wire)
    assert :ok = TestPipeline.send_bytes(wire, @do_)
    assert {:ok, @marker} = TestPipeline.recv(wire)

    twin = twin_open()
    inflater = inflate_open()

    chunks =
      for {message, plain} <- [
            {{:text, "one"}, "one"},
            {{:text, "two\n"}, "two\r\n"},
            {{:text, <<255>>}, <<255, 255>>}
          ] do
        assert :ok = Connection.push(conn, message)
        assert {:ok, chunk} = TestPipeline.recv(wire)
        assert chunk == twin_sync(twin, plain)
        assert inflate(inflater, chunk) == plain
        chunk
      end

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 3>>)
    assert {:ok, reply} = TestPipeline.recv(wire)
    assert reply == twin_sync(twin, <<255, 251, 3>>)
    assert inflate(inflater, reply) == <<255, 251, 3>>

    whole = inflate_open()

    assert inflate(whole, IO.iodata_to_binary([chunks, reply])) ==
             "one" <> "two\r\n" <> <<255, 255>> <> <<255, 251, 3>>
  end

  test "S5 Deflate.finish/1 ends the stream once and the terminal state touches no zlib" do
    z = :zlib.open()
    :ok = :zlib.deflateInit(z)
    sync = IO.iodata_to_binary(:zlib.deflate(z, "ok", :sync))

    assert {trailer, %{z: nil} = terminal} = apply(@deflate, :finish, [%{z: z}])
    inflater = inflate_open()
    assert inflate(inflater, sync <> IO.iodata_to_binary(trailer)) == "ok"
    assert :ok = :zlib.inflateEnd(inflater)

    worker = spawn_link(&worker_loop/0)
    :erlang.trace(worker, true, [:call])
    :erlang.trace_pattern({:zlib, :_, :_}, true, [:local])

    # Positive control: a known :zlib call in the traced worker must be seen.
    run_in(worker, fn -> :zlib.close(:zlib.open()) end)
    assert_receive {:trace, ^worker, :call, {:zlib, :open, []}}, 1_000
    drain_zlib_traces(worker)

    assert run_in(worker, fn -> apply(@deflate, :finish, [terminal]) end) == {[], %{z: nil}}
    refute_receive {:trace, ^worker, :call, {:zlib, _, _}}, 200
  end

  defp worker_loop do
    receive do
      {:run, from, ref, fun} ->
        result =
          try do
            {:ok, fun.()}
          catch
            kind, reason -> {:raised, kind, reason, __STACKTRACE__}
          end

        send(from, {ref, result})
        worker_loop()
    end
  end

  defp run_in(worker, fun) do
    ref = make_ref()
    send(worker, {:run, self(), ref, fun})
    assert_receive {^ref, result}, 1_000

    case result do
      {:ok, value} -> value
      {:raised, kind, reason, stack} -> :erlang.raise(kind, reason, stack)
    end
  end

  defp drain_zlib_traces(worker) do
    receive do
      {:trace, ^worker, :call, {:zlib, _, _}} -> drain_zlib_traces(worker)
    after
      100 -> :ok
    end
  end

  defp twin_open do
    z = :zlib.open()
    :ok = :zlib.deflateInit(z)
    z
  end

  defp twin_sync(z, plain), do: IO.iodata_to_binary(:zlib.deflate(z, plain, :sync))

  defp inflate_open do
    z = :zlib.open()
    :ok = :zlib.inflateInit(z)
    z
  end

  defp inflate(z, bytes), do: IO.iodata_to_binary(:zlib.inflate(z, bytes))
end
