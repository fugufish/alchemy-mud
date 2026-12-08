defmodule AlchemyEcho.SiblingCoexistenceTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.{Connection, TestPipeline}

  @echo Module.concat([AlchemyEcho, Handler])
  @telnet Module.concat([AlchemyTelnet, Handler])

  for order <- [:telnet_first, :echo_first] do
    test "S2 #{order}: telnet answers 0, 3 and 6; echo stays silent" do
      handlers =
        case unquote(order) do
          :telnet_first ->
            [{@telnet, notify: self()}, {@echo, notify: self()}]

          :echo_first ->
            [{@echo, notify: self()}, {@telnet, notify: self()}]
        end

      wire =
        TestPipeline.open(:test_transport,
          handlers: handlers,
          session: {AlchemyCore.TestSession, notify: self()}
        )

      conn = TestPipeline.conn_pid(wire)

      assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 0>>)
      assert {:ok, <<255, 251, 0>>} = TestPipeline.recv(wire)
      assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 3>>)
      assert {:ok, <<255, 251, 3>>} = TestPipeline.recv(wire)
      assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 6>>)
      assert recv_exact(wire, 6) == <<255, 251, 6, 255, 252, 6>>
      assert queued(wire) == []

      assert_receive {:alchemy_telnet, :negotiated, {:do, 0}, {:yes, :empty}}
      assert_receive {:alchemy_telnet, :negotiated, {:do, 3}, {:yes, :empty}}
      assert_receive {:alchemy_telnet, :negotiated, {:do, 6}, nil}
      refute_received {:alchemy_echo, _, _, _}

      options = Connection.info(conn).options
      assert options[0].local == :yes
      assert options[3].local == :yes
      assert options[6].local == :no
      refute Map.has_key?(options, 1)
    end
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
