defmodule AlchemyCore.ProtocolPipelineTest do
  use ExUnit.Case, async: false
  alias AlchemyCore.TestPipeline, as: Pipeline
  alias AlchemyCore.TestPluginStartup

  test "S4 unclaimed prompt is NVT encoded by the default pipeline" do
    wire = Pipeline.open(:test_transport, session: {AlchemyCore.TestSession, notify: self()})
    assert :ok = AlchemyCore.Connection.push(Pipeline.conn_pid(wire), {:prompt, "a\nb"})
    assert {:ok, "a\r\nb"} = Pipeline.recv(wire)
  end

  test "S3 registered handler decodes and encodes on a TCP connection" do
    Pipeline.s3(:tcp)
  end

  test "S3 peer resolves registered protocol handler through plugin loader" do
    TestPluginStartup.with_peer(
      [:protocol],
      [:protocol],
      [
        {:alchemy_core, AlchemyCore.TcpListener,
         [connection: [protocol_handlers: [:test_line], session: AlchemyCore.TestEchoSession]]}
      ],
      fn peer, result, listener ->
        assert {:ok, _} = result
        assert is_pid(listener)
        {:ok, port} = :peer.call(peer, TestPluginStartup, :listener_port, [])
        {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false], 1_000)
        assert :ok = :gen_tcp.send(socket, "hello\r\n")
        assert {:ok, "<<hello>>\r\n"} = :gen_tcp.recv(socket, 0, 1_000)
        :ok = :gen_tcp.close(socket)
      end
    )
  end
end
