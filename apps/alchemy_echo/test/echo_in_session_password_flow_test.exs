defmodule AlchemyEcho.PasswordSession do
  @moduledoc false
  @behaviour Alchemy.Session

  @impl true
  def init(_context, opts),
    do: {:ok, opts[:notify], [AlchemyEcho.suppress(), {:prompt, "Password: "}]}

  @impl true
  def handle_frame({:line, secret}, notify) do
    send(notify, {:password_read, secret})
    {:ok, notify, [AlchemyEcho.restore(), {:text, "Hello\r\n"}]}
  end

  def handle_frame(_frame, notify), do: {:ok, notify, []}
end

defmodule AlchemyEcho.InSessionPasswordFlowTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.{Connection, TestPipeline}

  @handler Module.concat([AlchemyEcho, Handler])

  test "a session suppresses echo before its prompt and restores it after the secret" do
    wire =
      TestPipeline.open(:test_transport,
        handlers: [{@handler, notify: self()}],
        session: {AlchemyEcho.PasswordSession, notify: self()}
      )

    conn = TestPipeline.conn_pid(wire)

    assert recv_exact(wire, 13) == <<255, 251, 1, "Password: ">>

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 1>>)
    assert_receive {:alchemy_echo, :negotiated, {:do, 1}, {:yes, :empty}}
    assert Connection.info(conn).options[1].local == :yes

    assert :ok = TestPipeline.send_bytes(wire, "hunter2\r\n")
    assert_receive {:password_read, "hunter2"}
    assert recv_exact(wire, 10) == <<255, 252, 1, "Hello", "\r\n">>
    assert Connection.info(conn).options[1].local == :wantno
  end

  test "suppress/0 and restore/0 build the in-band option requests" do
    assert AlchemyEcho.suppress() == {:request_option, :will, 1}
    assert AlchemyEcho.restore() == {:request_option, :wont, 1}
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
