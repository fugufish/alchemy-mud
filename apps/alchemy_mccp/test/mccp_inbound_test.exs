defmodule AlchemyMccp.InboundTest do
  use ExUnit.Case, async: false
  alias AlchemyCore.{Connection, TestPipeline}
  @handler Module.concat([AlchemyMccp, Handler])

  @parser AlchemyCore.Telnet.Parser

  setup do
    on_exit(fn ->
      :erlang.trace_pattern({@parser, :feed, :_}, false, [:local])
      :erlang.trace_pattern({:zlib, :inflate, :_}, false, [:local])
      :erlang.trace_pattern({:zlib, :inflateInit, :_}, false, [:local])
    end)

    :ok
  end

  test "S6 client bytes stay on the parser path and are never inflated" do
    wire =
      TestPipeline.open(:test_transport,
        handlers: [{@handler, notify: self()}, {AlchemyMccp.TestSibling201, notify: self()}],
        session: {AlchemyCore.TestSession, notify: self()}
      )

    conn = TestPipeline.conn_pid(wire)
    assert {:ok, <<255, 251, 86>>} = TestPipeline.recv(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 86>>)
    assert {:ok, <<255, 250, 86, 255, 240>>} = TestPipeline.recv(wire)
    inflater = inflate_open()

    :erlang.trace(conn, true, [:call])
    :erlang.trace_pattern({@parser, :feed, :_}, true, [:local])
    :erlang.trace_pattern({:zlib, :inflate, :_}, true, [:local])
    :erlang.trace_pattern({:zlib, :inflateInit, :_}, true, [:local])

    assert :ok = TestPipeline.send_bytes(wire, "hi\r\n")
    assert_receive {:session_frame, ^conn, {:line, "hi"}}, 1_000
    # Positive control: the tracer sees the conn's own parser call for these bytes.
    assert_receive {:trace, ^conn, :call, {@parser, :feed, [_, "hi\r\n"]}}, 1_000

    for byte <- [255, 253, 201], do: assert(:ok = TestPipeline.send_bytes(wire, <<byte>>))
    assert {:ok, reply} = TestPipeline.recv(wire)
    assert inflate(inflater, reply) == <<255, 251, 201>>
    assert_receive {:mccp_sibling, 201, :negotiated, {:do, 201}}, 1_000
    assert Connection.info(conn).options[201].local == :yes

    assert :ok = TestPipeline.send_bytes(wire, <<255, 250, 201, "a", 255>>)
    assert :ok = TestPipeline.send_bytes(wire, <<255, "b", 255, 240>>)
    assert_receive {:session_frame, ^conn, {:mccp_sibling_sb, 201, <<"a", 255, "b">>}}, 1_000

    refute_receive {:trace, ^conn, :call, {:zlib, :inflate, _}}, 200
    refute_received {:trace, ^conn, :call, {:zlib, :inflateInit, _}}
    :erlang.trace(conn, false, [:call])
  end

  defp inflate_open do
    z = :zlib.open()
    :ok = :zlib.inflateInit(z)
    z
  end

  defp inflate(z, bytes), do: IO.iodata_to_binary(:zlib.inflate(z, bytes))
end
