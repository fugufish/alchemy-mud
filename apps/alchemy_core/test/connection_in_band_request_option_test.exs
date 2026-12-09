defmodule AlchemyCore.InBandFixture.Owner do
  @moduledoc false
  @behaviour Alchemy.Protocol.Handler

  @impl true
  def options, do: [42]

  @impl true
  def init(opts), do: {:ok, opts[:notify], []}

  @impl true
  def negotiate({:request, verb, option} = event, notify) do
    send(notify, {:owner_request, event})
    {:ok, notify, [{verb, option}]}
  end

  def negotiate(_event, notify), do: {:ok, notify, []}

  @impl true
  def decode(_event, state), do: {:pass, state}

  @impl true
  def encode(_message, _state), do: :pass
end

defmodule AlchemyCore.InBandFixture.Session do
  @moduledoc false
  @behaviour Alchemy.Session

  alias AlchemyCore.Connection

  @impl true
  def init(%{connection: conn}, opts), do: {:ok, {conn, opts}, Keyword.get(opts, :init, [])}

  @impl true
  def handle_frame({:line, line}, {conn, opts} = state) do
    case Map.get(Keyword.get(opts, :frames, %{}), line, []) do
      :call ->
        send(opts[:notify], {:in_connection_result, Connection.request_option(conn, :will, 42)})
        {:ok, state, []}

      messages ->
        {:ok, state, messages}
    end
  end

  def handle_frame(_frame, state), do: {:ok, state, []}
end

defmodule AlchemyCore.ConnectionInBandRequestOptionTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.{Connection, TestPipeline}
  alias AlchemyCore.InBandFixture.{Owner, Session}

  test "a {:request_option, ...} message from init/2 is sent before the text after it" do
    wire = open(init: [{:request_option, :will, 42}, {:text, "Password: "}])

    assert recv_exact(wire, 13) == <<255, 251, 42, "Password: ">>
    assert_receive {:owner_request, {:request, :will, 42}}
  end

  test "a {:request_option, ...} message from handle_frame/2 is sent in order" do
    wire = open(frames: %{"pw" => [{:text, "A"}, {:request_option, :will, 42}, {:text, "B"}]})

    assert :ok = TestPipeline.send_bytes(wire, "pw\r\n")
    assert recv_exact(wire, 5) == <<"A", 255, 251, 42, "B">>
    assert_receive {:owner_request, {:request, :will, 42}}
  end

  test "an unowned option is a no-op and later messages still go out" do
    wire = open(init: [{:request_option, :will, 200}, {:text, "ok"}])
    conn = TestPipeline.conn_pid(wire)

    assert {:ok, "ok"} = TestPipeline.recv(wire)
    refute_received {:owner_request, _}
    assert Process.alive?(conn)
  end

  test "request_option/3 from inside the connection returns {:error, :in_connection}" do
    wire = open(frames: %{"call" => :call})
    conn = TestPipeline.conn_pid(wire)

    assert :ok = TestPipeline.send_bytes(wire, "call\r\n")
    assert_receive {:in_connection_result, {:error, :in_connection}}
    refute_received {:owner_request, _}
    assert Process.alive?(conn)
  end

  test "an invalid in-band request raises in the connection" do
    wire = open(frames: %{"bad" => [{:request_option, :will, 256}]})
    conn = TestPipeline.conn_pid(wire)
    ref = Process.monitor(conn)

    ExUnit.CaptureLog.capture_log(fn ->
      # The connection may already be down when send_bytes returns.
      TestPipeline.send_bytes(wire, "bad\r\n")
      assert_receive {:DOWN, ^ref, :process, ^conn, {%ArgumentError{}, _}}, 1_000
    end)

    refute_received {:owner_request, _}
  end

  defp open(session_opts) do
    TestPipeline.open(:test_transport,
      handlers: [{Owner, notify: self()}],
      session: {Session, Keyword.put(session_opts, :notify, self())}
    )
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
