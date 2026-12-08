defmodule AlchemyCore.ConnectionRequestOptionTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.{Connection, TestPipeline, TestTransport}

  test "request_option delivers to the first owner only and keeps that owner's state" do
    wire =
      open([
        {AlchemyCore.RequestOptionFixture.First, notify: self(), id: :first},
        {AlchemyCore.RequestOptionFixture.Second, notify: self(), id: :second}
      ])

    conn = TestPipeline.conn_pid(wire)

    assert :ok = request(conn, :will, 42)
    assert_receive {:request_owner, :first, {:request, :will, 42}, 1}
    refute_received {:request_owner, :second, _, _}
    assert {:ok, <<255, 251, 42>>} = TestPipeline.recv(wire)

    assert :ok = request(conn, :do, 99)
    assert_receive {:request_owner, :second, {:request, :do, 99}, 1}
    refute_received {:request_owner, :first, _, _}
    assert {:ok, <<255, 253, 99>>} = TestPipeline.recv(wire)

    assert :ok = request(conn, :wont, 42)
    assert_receive {:request_owner, :first, {:request, :wont, 42}, 2}
    refute_received {:request_owner, :second, _, _}
    assert {:ok, <<255, 252, 42>>} = TestPipeline.recv(wire)
    assert queued(wire) == []
  end

  test "request_option applies handler output in order, before a transform it enables" do
    wire = open([{AlchemyCore.RequestOptionFixture.Ordered, []}])
    conn = TestPipeline.conn_pid(wire)

    assert :ok = request(conn, :will, 60)
    assert recv_exact(wire, 6) == <<255, 251, 60, 255, 253, 61>>
    assert :ok = apply(Connection, :push, [conn, {:text, "Z"}])
    assert {:ok, "[Z]"} = TestPipeline.recv(wire)
  end

  test "request_option returns :ok when the owner emits nothing" do
    wire = open([{AlchemyCore.RequestOptionFixture.Silent, notify: self(), id: :silent}])
    conn = TestPipeline.conn_pid(wire)
    before = Connection.info(conn).options

    assert :ok = request(conn, :wont, 70)
    assert_receive {:request_owner, :silent, {:request, :wont, 70}, 1}
    refute_output(wire)
    assert Connection.info(conn).options == before
    assert Process.alive?(conn)
  end

  test "request_option accepts the boundary verbs and option codes" do
    wire = open([{AlchemyCore.RequestOptionFixture.Silent, notify: self(), id: :silent}])
    conn = TestPipeline.conn_pid(wire)

    assert :ok = request(conn, :will, 0)
    assert :ok = request(conn, :dont, 255)
    assert_receive {:request_owner, :silent, {:request, :will, 0}, 1}
    assert_receive {:request_owner, :silent, {:request, :dont, 255}, 2}
    refute_output(wire)
  end

  test "invalid verb or option returns {:error, :invalid_request} and does not call the owner" do
    wire = open([{AlchemyCore.RequestOptionFixture.First, notify: self(), id: :first}])
    conn = TestPipeline.conn_pid(wire)

    for {verb, option} <- [
          {:enable, 42},
          {:will, 256},
          {:will, -1},
          {:will, 1.0},
          {"will", 42},
          {:will, :echo}
        ] do
      assert {:error, :invalid_request} = request(conn, verb, option)
    end

    refute_received {:request_owner, :first, _, _}
    refute_output(wire)
    assert Process.alive?(conn)
  end

  test "an unowned option returns {:error, :unowned_option} without state or wire changes" do
    wire = open([{AlchemyCore.RequestOptionFixture.First, notify: self(), id: :first}])
    conn = TestPipeline.conn_pid(wire)
    before = Connection.info(conn).options

    assert {:error, :unowned_option} = request(conn, :will, 200)
    assert Connection.info(conn).options == before
    refute_received {:request_owner, :first, _, _}
    refute_output(wire)
    assert Process.alive?(conn)
  end

  test "a gone connection returns {:error, :closed}" do
    wire = open([{AlchemyCore.RequestOptionFixture.First, notify: self(), id: :first}])
    conn = TestPipeline.conn_pid(wire)
    TestPipeline.close(wire)
    assert {:error, :closed} = request(conn, :will, 42)

    gone = spawn(fn -> :ok end)
    ref = Process.monitor(gone)
    assert_receive {:DOWN, ^ref, :process, ^gone, _}
    assert {:error, :closed} = request(gone, :will, 42)
  end

  test "a closing connection returns {:error, :closed} without calling the owner" do
    wire =
      TestPipeline.open(:test_transport,
        handlers: [{AlchemyCore.RequestOptionFixture.First, notify: self(), id: :first}],
        session: AlchemyCore.RequestOptionFixture.ClosingSession
      )

    conn = TestPipeline.conn_pid(wire)
    :ok = TestTransport.stall(wire.client)
    assert :ok = TestPipeline.send_bytes(wire, "stop\r\n")
    assert Process.alive?(conn)
    assert {:error, :closed} = request(conn, :will, 42)
    refute_received {:request_owner, :first, {:request, _, _}, _}
    assert Process.alive?(conn)
  end

  test "output queue overflow returns {:error, :slow_client} and closes the connection" do
    wire =
      TestPipeline.open(:test_transport,
        handlers: [{AlchemyCore.RequestOptionFixture.First, notify: self(), id: :first}],
        max_output_queue_bytes: 2
      )

    conn = TestPipeline.conn_pid(wire)
    ref = Process.monitor(conn)
    :ok = TestTransport.stall(wire.client)
    assert {:error, :slow_client} = request(conn, :will, 42)
    assert :ok = TestTransport.await_closed(wire.client, 1_000)
    assert_receive {:DOWN, ^ref, :process, ^conn, {:shutdown, :slow_client}}, 1_000
  end

  test "an owner with no {:request, ...} clause crashes only its connection" do
    victim =
      TestPipeline.open(:test_transport, handlers: [AlchemyCore.RequestOptionFixture.Unprepared])

    other =
      TestPipeline.open(:test_transport,
        handlers: [AlchemyCore.TestProtocol.Line],
        session: AlchemyCore.TestEchoSession
      )

    victim_conn = TestPipeline.conn_pid(victim)
    other_conn = TestPipeline.conn_pid(other)

    assert {:error, :closed} = request(victim_conn, :will, 77)
    refute Process.alive?(victim_conn)

    assert :ok = TestPipeline.send_bytes(other, "hi\r\n")
    assert {:ok, "<<hi>>\r\n"} = TestPipeline.recv(other)
    assert Process.alive?(other_conn)
  end

  defp open(handlers) do
    TestPipeline.open(:test_transport,
      handlers: handlers,
      session: {AlchemyCore.TestSession, notify: self()}
    )
  end

  defp request(conn, verb, option) do
    apply(Connection, :request_option, [conn, verb, option])
  end

  defp queued(wire) do
    wire.client |> :sys.get_state() |> Map.fetch!(:output) |> :queue.to_list()
  end

  defp refute_output(wire) do
    Process.sleep(30)
    assert queued(wire) == []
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

defmodule AlchemyCore.RequestOptionFixture.First do
  @moduledoc false
  @behaviour Alchemy.Protocol.Handler

  @impl true
  def options, do: [42]

  @impl true
  def init(opts), do: {:ok, %{notify: opts[:notify], id: opts[:id], n: 0}, []}

  @impl true
  def negotiate({:request, verb, option}, state) when verb in [:will, :wont, :do, :dont] do
    state = %{state | n: state.n + 1}
    notify(state, {:request, verb, option})
    {:ok, state, [{verb, option}]}
  end

  def negotiate(_event, state), do: {:ok, state, []}

  @impl true
  def decode(_event, state), do: {:pass, state}

  @impl true
  def encode(_message, _state), do: :pass

  defp notify(%{notify: nil}, _event), do: :ok

  defp notify(state, event),
    do: send(state.notify, {:request_owner, state.id, event, state.n})
end

defmodule AlchemyCore.RequestOptionFixture.Second do
  @moduledoc false
  @behaviour Alchemy.Protocol.Handler

  @impl true
  def options, do: [42, 99]

  @impl true
  def init(opts), do: {:ok, %{notify: opts[:notify], id: opts[:id], n: 0}, []}

  @impl true
  def negotiate({:request, verb, option}, state) when verb in [:will, :wont, :do, :dont] do
    state = %{state | n: state.n + 1}
    notify(state, {:request, verb, option})
    {:ok, state, [{verb, option}]}
  end

  def negotiate(_event, state), do: {:ok, state, []}

  @impl true
  def decode(_event, state), do: {:pass, state}

  @impl true
  def encode(_message, _state), do: :pass

  defp notify(%{notify: nil}, _event), do: :ok

  defp notify(state, event),
    do: send(state.notify, {:request_owner, state.id, event, state.n})
end

defmodule AlchemyCore.RequestOptionFixture.Silent do
  @moduledoc false
  @behaviour Alchemy.Protocol.Handler

  @impl true
  def options, do: [0, 70, 255]

  @impl true
  def init(opts), do: {:ok, %{notify: opts[:notify], id: opts[:id], n: 0}, []}

  @impl true
  def negotiate({:request, _verb, _option} = event, state) do
    state = %{state | n: state.n + 1}
    if state.notify, do: send(state.notify, {:request_owner, state.id, event, state.n})
    {:ok, state, []}
  end

  def negotiate(_event, state), do: {:ok, state, []}

  @impl true
  def decode(_event, state), do: {:pass, state}

  @impl true
  def encode(_message, _state), do: :pass
end

defmodule AlchemyCore.RequestOptionFixture.Ordered do
  @moduledoc false
  @behaviour Alchemy.Protocol.Handler

  @impl true
  def options, do: [60, 61]

  @impl true
  def init(_opts), do: {:ok, false, []}

  @impl true
  def negotiate({:request, :will, 60}, false), do: {:ok, true, [{:will, 60}, {:do, 61}]}
  def negotiate(_event, state), do: {:ok, state, []}

  @impl true
  def decode(_event, state), do: {:pass, state}

  @impl true
  def encode(_message, _state), do: :pass

  @impl true
  def output_transform(true), do: {AlchemyCore.TestProtocol.Bracket, nil}
  def output_transform(false), do: nil
end

defmodule AlchemyCore.RequestOptionFixture.Unprepared do
  @moduledoc false
  @behaviour Alchemy.Protocol.Handler

  @impl true
  def options, do: [77]

  @impl true
  def init(_opts), do: {:ok, nil, []}

  @impl true
  def negotiate({verb, _option}, state) when verb in [:will, :wont, :do, :dont, :timeout],
    do: {:ok, state, []}

  @impl true
  def decode(_event, state), do: {:pass, state}

  @impl true
  def encode(_message, _state), do: :pass
end

defmodule AlchemyCore.RequestOptionFixture.ClosingSession do
  @moduledoc false
  @behaviour Alchemy.Session

  @impl true
  def init(_context, _opts), do: {:ok, nil, []}

  @impl true
  def handle_frame({:line, "stop"}, _state), do: {:stop, :normal, nil, [{:text, "bye"}]}
  def handle_frame(_frame, state), do: {:ok, state, []}
end
