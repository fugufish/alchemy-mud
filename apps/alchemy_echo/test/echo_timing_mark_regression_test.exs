defmodule AlchemyEcho.TimingMarkRegressionTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.{Connection, TestPipeline}

  @handler Module.concat([AlchemyTelnet, Handler])

  test "S16 each DO 6 yields WILL 6, WONT 6 and leaves options[6].local at :no" do
    wire =
      TestPipeline.open(:test_transport,
        handlers: [@handler],
        session: AlchemyCore.TestSession
      )

    conn = TestPipeline.conn_pid(wire)

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 6>>)
    assert recv_exact(wire, 6) == <<255, 251, 6, 255, 252, 6>>
    assert Connection.info(conn).options[6].local == :no
    assert Process.alive?(conn)

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 6>>)
    assert recv_exact(wire, 6) == <<255, 251, 6, 255, 252, 6>>
    assert Connection.info(conn).options[6].local == :no
    assert Process.alive?(conn)
    assert queued(wire) == []
  end

  defp queued(wire) do
    wire.client |> :sys.get_state() |> Map.fetch!(:output) |> :queue.to_list()
  end

  defp recv_exact(wire, count), do: recv_exact(wire, count, <<>>)

  defp recv_exact(_wire, count, bytes) when byte_size(bytes) >= count do
    assert byte_size(bytes) == count
    bytes
  end

  defp recv_exact(wire, count, bytes) do
    assert {:ok, chunk} = TestPipeline.recv(wire)
    recv_exact(wire, count, bytes <> chunk)
  end
end
