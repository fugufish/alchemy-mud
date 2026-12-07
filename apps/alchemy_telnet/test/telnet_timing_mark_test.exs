defmodule AlchemyTelnet.TimingMarkTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.{Connection, TestPipeline}
  @handler Module.concat([AlchemyTelnet, Handler])

  test "S4 each DO 6 is answered in stream order and leaves the option off" do
    wire =
      TestPipeline.open(:test_transport,
        handlers: [@handler, AlchemyCore.TestProtocol.Line],
        session: AlchemyCore.TestEchoSession
      )

    conn = TestPipeline.conn_pid(wire)
    assert :ok = TestPipeline.send_bytes(wire, ["one\r\n", <<255, 253, 6>>, "two\r\n"])
    expected = ["<<one>>\r\n", <<255, 251, 6, 255, 252, 6>>, "<<two>>\r\n"]
    assert recv_exact(wire, IO.iodata_length(expected)) == IO.iodata_to_binary(expected)
    assert Connection.info(conn).options[6].local == :no
    assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 6>>)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 6>>)
    assert recv_exact(wire, 6) == <<255, 251, 6, 255, 252, 6>>
    assert {:timeout, _} = catch_exit(TestPipeline.recv(wire, 200))
    assert Connection.info(conn).options[6].local == :no
  end

  defp recv_exact(wire, count), do: recv_exact(wire, count, <<>>)

  defp recv_exact(_wire, count, bytes) when byte_size(bytes) == count, do: bytes

  defp recv_exact(wire, count, bytes) when byte_size(bytes) < count do
    assert {:ok, chunk} = TestPipeline.recv(wire)
    recv_exact(wire, count, bytes <> chunk)
  end
end
