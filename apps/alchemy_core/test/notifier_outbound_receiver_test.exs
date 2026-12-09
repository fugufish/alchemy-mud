defmodule AlchemyCore.NotifierOutboundReceiverTest do
  # S7 coverage (unmodified): apps/alchemy_core/test/dependency_graph_test.exs
  # S9 coverage (unmodified): apps/alchemy_core/test/notifier_outbound_frame_test.exs
  # and apps/alchemy_core/test/notifier_session_routes_test.exs
  # Also left unmodified: apps/alchemy_core/test/notifier_expiry_test.exs
  # and apps/alchemy_core/test/notifier_dead_letter_test.exs

  use AlchemyCore.NotifierCase, async: false

  alias AlchemyCore.Notifier.{Delivery, SessionRoutes}
  alias AlchemyCore.TestTransport

  defmodule PidOutbound do
    @behaviour Alchemy.Outbound

    def push(pid, frame) do
      send(pid, frame)
      :ok
    end
  end

  defmodule SlowOutbound do
    @behaviour Alchemy.Outbound

    def push(_pid, _frame), do: {:error, :slow_client}
  end

  defmodule DyingOutbound do
    @behaviour Alchemy.Outbound

    def push(pid, _frame), do: GenServer.call(pid, :ping)
  end

  defmodule NoprocOutbound do
    @behaviour Alchemy.Outbound

    # The pid stays alive until this callback runs. Killing it earlier lets
    # SessionRoutes clear the binding on :DOWN, and Delivery would return
    # {:error, :closed_session} from lookup without ever calling this module.
    def push(pid, _frame) do
      send(self(), {:noproc_outbound_invoked, pid})
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)

      receive do
        {:DOWN, ^ref, :process, ^pid, _} -> :ok
      after
        1_000 -> exit({:noproc_outbound, :pid_still_alive})
      end

      GenServer.call(pid, :ping)
    end
  end

  defmodule BareExitOutbound do
    @behaviour Alchemy.Outbound

    def push(pid, {:text, "noproc"}) do
      true = Process.alive?(pid)
      exit(:noproc)
    end

    def push(pid, _frame) do
      true = Process.alive?(pid)
      exit(:shutdown)
    end
  end

  defmodule CrashOutbound do
    @behaviour Alchemy.Outbound

    def push(pid, _frame), do: GenServer.call(pid, :ping)
  end

  defmodule TimeoutThenDieOutbound do
    @behaviour Alchemy.Outbound

    def push(pid, _frame) do
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)

      receive do
        {:DOWN, ^ref, :process, ^pid, _} -> :ok
      after
        1_000 -> exit({:timeout_then_die, :pid_still_alive})
      end

      exit(:timeout)
    end
  end

  defmodule TimeoutExitOutbound do
    @behaviour Alchemy.Outbound

    def push(pid, _frame) do
      true = Process.alive?(pid)
      exit(:timeout)
    end
  end

  defmodule RaisingOutbound do
    @behaviour Alchemy.Outbound

    def push(_pid, _frame), do: raise("outbound callback raised")
  end

  defmodule ClosedSessionOutbound do
    @behaviour Alchemy.Outbound

    def push(pid, _frame) do
      send(pid, :closed_session_invoked)
      {:error, :closed_session}
    end
  end

  defmodule RecordingOutbound do
    @behaviour Alchemy.Outbound

    def push(pid, frame) do
      send(pid, {:invoked, frame})
      :ok
    end
  end

  defmodule ExitOnCall do
    use GenServer

    def start_link(reason), do: GenServer.start_link(__MODULE__, reason)
    def init(reason), do: {:ok, reason}
    def handle_call(:ping, _from, reason), do: exit(reason)
  end

  defmodule PingServer do
    use GenServer

    def start_link(_arg), do: GenServer.start_link(__MODULE__, nil)
    def init(_arg), do: {:ok, nil}
    def handle_call(:ping, _from, state), do: {:reply, :ok, state}
  end

  defmodule DyingOnPush do
    use GenServer

    def start_link(_arg), do: GenServer.start_link(__MODULE__, nil)
    def init(_arg), do: {:ok, nil}

    def handle_call({:push, _frame}, _from, state) do
      Process.exit(self(), :kill)
      {:reply, :ok, state}
    end
  end

  defmodule BoomOnPush do
    use GenServer

    def start_link(_arg), do: GenServer.start_link(__MODULE__, nil)
    def init(_arg), do: {:ok, nil}
    def handle_call({:push, _frame}, _from, _state), do: exit(:boom)
  end

  setup do
    :erlang.trace_pattern({AlchemyCore.Connection, :push, 2}, true, [:global])
    :erlang.trace(:all, true, [:call, {:tracer, self()}])

    on_exit(fn ->
      :erlang.trace(:all, false, [:call])
      :erlang.trace_pattern({AlchemyCore.Connection, :push, 2}, false, [:global])
    end)

    :ok
  end

  test "S1 a bound connection receives {:text, text}, the row acks, and lookup_receiver names Connection" do
    session_id = unique_session()
    incarnation = "inc"
    {client, conn} = open_connection()
    :ok = SessionRoutes.bind(session_id, incarnation, conn)
    result = enqueue_outbound(session_id, incarnation, "hello")
    start_isolated_notifier()

    assert_receive {:trace, _caller, :call,
                    {AlchemyCore.Connection, :push, [^conn, {:text, "hello"}]}},
                   5_000

    assert_recv_contains(client, "hello")
    assert %{state: "acked"} = await_row(result.id, &(&1.state == "acked"))

    assert {:ok, {^conn, AlchemyCore.Connection}} =
             SessionRoutes.lookup_receiver(session_id, incarnation)

    assert {:ok, ^conn} = SessionRoutes.lookup(session_id, incarnation)
  end

  test "S2 PidOutbound receives the frame and Connection.push is not called" do
    session_id = unique_session()
    incarnation = "inc"
    pid = receiver()
    :ok = SessionRoutes.bind(session_id, incarnation, pid, PidOutbound)
    result = enqueue_outbound(session_id, incarnation, "hello")
    start_isolated_notifier()

    assert_receive {:received, ^pid, {:text, "hello"}}, 5_000
    assert %{state: "acked"} = await_row(result.id, &(&1.state == "acked"))
    await_traces_delivered()
    drain_receiver(pid)
    refute_received {:trace, _, :call, {AlchemyCore.Connection, :push, _}}
    refute_received {:received, ^pid, {:"$gen_call", _, _}}
  end

  test "a mixed population delivers through Connection and PidOutbound in one run" do
    session_a = unique_session()
    session_b = unique_session()
    incarnation = "inc"
    a_text = "alpha-#{System.unique_integer([:positive])}"
    b_text = "beta-#{System.unique_integer([:positive])}"
    {client_a, conn_a} = open_connection()
    pid_b = receiver()

    :ok = SessionRoutes.bind(session_a, incarnation, conn_a)
    :ok = SessionRoutes.bind(session_b, incarnation, pid_b, PidOutbound)

    result_a = enqueue_outbound(session_a, incarnation, a_text)
    result_b = enqueue_outbound(session_b, incarnation, b_text)
    start_isolated_notifier()

    assert %{state: "acked"} = await_row(result_a.id, &(&1.state == "acked"))
    assert %{state: "acked"} = await_row(result_b.id, &(&1.state == "acked"))
    assert_receive {:received, ^pid_b, {:text, ^b_text}}, 5_000
    await_traces_delivered()
    drain_receiver(pid_b)
    refute_received {:received, ^pid_b, {:text, ^a_text}}
    output = recv_until(client_a, a_text)
    assert output =~ a_text
    refute output =~ b_text

    assert [[^conn_a, {:text, ^a_text}]] = push_traces()
  end

  test "bind/4 is idempotent for one module, rejects another, and drops the receiver on exit" do
    session_id = unique_session()
    incarnation = "inc"
    pid = receiver()

    assert :ok = SessionRoutes.bind(session_id, incarnation, pid, PidOutbound)
    assert :ok = SessionRoutes.bind(session_id, incarnation, pid, PidOutbound)

    assert {:error, :module_mismatch} =
             SessionRoutes.bind(session_id, incarnation, pid, SlowOutbound)

    assert {:ok, {^pid, PidOutbound}} = SessionRoutes.lookup_receiver(session_id, incarnation)
    assert {:ok, ^pid} = SessionRoutes.lookup(session_id, incarnation)

    assert {:error, :module_mismatch} = SessionRoutes.bind(session_id, incarnation, pid)
    assert {:ok, {^pid, PidOutbound}} = SessionRoutes.lookup_receiver(session_id, incarnation)

    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, :killed}, 1_000
    assert :ok = await_lookup_receiver_error(session_id, incarnation)
  end

  test "S3 DyingOutbound's wrapped normal exit is an uncharged closed session" do
    session_id = unique_session()
    incarnation = "inc"
    pid = start_temporary(ExitOnCall, :normal)
    :ok = SessionRoutes.bind(session_id, incarnation, pid, DyingOutbound)

    assert {:error, :closed_session} =
             Delivery.deliver(outbound_delivery(session_id, incarnation, "late"), nil)
  end

  test "S3 DyingOutbound postpones the queued row without charging" do
    session_id = unique_session()
    incarnation = "inc"
    pid = start_temporary(ExitOnCall, :normal)
    :ok = SessionRoutes.bind(session_id, incarnation, pid, DyingOutbound)
    result = enqueue_outbound(session_id, incarnation, "late")
    start_isolated_notifier()

    assert %{state: "pending", attempts: 0, postponements: postponements} =
             await_row(result.id, &uncharged_postponement?/1)

    assert postponements >= 1
  end

  test "S3 NoprocOutbound's wrapped noproc exit is a closed session and the double runs" do
    session_id = unique_session()
    incarnation = "inc"
    pid = start_temporary(PingServer)
    :ok = SessionRoutes.bind(session_id, incarnation, pid, NoprocOutbound)

    assert {:error, :closed_session} =
             Delivery.deliver(outbound_delivery(session_id, incarnation, "late"), nil)

    assert_received {:noproc_outbound_invoked, ^pid}
  end

  test "S3 the default receiver's death on push is an uncharged closed session" do
    session_id = unique_session()
    incarnation = "inc"
    pid = start_temporary(DyingOnPush)
    :ok = SessionRoutes.bind(session_id, incarnation, pid)

    assert {:error, :closed_session} =
             Delivery.deliver(outbound_delivery(session_id, incarnation, "late"), nil)
  end

  test "S3 the default receiver's death on push postpones the queued row without charging" do
    session_id = unique_session()
    incarnation = "inc"
    pid = start_temporary(DyingOnPush)
    :ok = SessionRoutes.bind(session_id, incarnation, pid)
    result = enqueue_outbound(session_id, incarnation, "late")
    start_isolated_notifier()

    assert %{state: "pending", attempts: 0, postponements: postponements} =
             await_row(result.id, &uncharged_postponement?/1)

    assert postponements >= 1
  end

  test "S3 a binding killed before delivery is an uncharged closed session" do
    session_id = unique_session()
    incarnation = "inc"
    pid = start_temporary(PingServer)
    :ok = SessionRoutes.bind(session_id, incarnation, pid)
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, :killed}, 1_000
    assert :ok = await_lookup_error(session_id, incarnation)

    assert {:error, :closed_session} =
             Delivery.deliver(outbound_delivery(session_id, incarnation, "late"), nil)
  end

  test "TimeoutThenDieOutbound charges a timeout exit even though the pid is already dead" do
    session_id = unique_session()
    incarnation = "inc"
    pid = start_temporary(PingServer)
    :ok = SessionRoutes.bind(session_id, incarnation, pid, TimeoutThenDieOutbound)

    assert {:error, {:receiver_exit, :timeout}} =
             Delivery.deliver(outbound_delivery(session_id, incarnation, "late"), nil)

    refute Process.alive?(pid)
  end

  test "TimeoutThenDieOutbound charges the queued row and does not postpone" do
    session_id = unique_session()
    incarnation = "inc"
    pid = start_temporary(PingServer)
    :ok = SessionRoutes.bind(session_id, incarnation, pid, TimeoutThenDieOutbound)
    result = enqueue_outbound(session_id, incarnation, "late")
    start_isolated_notifier()

    assert_charged(result.id)
  end

  test "CrashOutbound charges a wrapped custom exit" do
    session_id = unique_session()
    incarnation = "inc"
    pid = start_temporary(ExitOnCall, :boom)
    :ok = SessionRoutes.bind(session_id, incarnation, pid, CrashOutbound)

    assert {:error, {:receiver_exit, {:boom, _}}} =
             Delivery.deliver(outbound_delivery(session_id, incarnation, "late"), nil)
  end

  test "CrashOutbound charges the queued row and does not postpone" do
    session_id = unique_session()
    incarnation = "inc"
    pid = start_temporary(ExitOnCall, :boom)
    :ok = SessionRoutes.bind(session_id, incarnation, pid, CrashOutbound)
    result = enqueue_outbound(session_id, incarnation, "late")
    start_isolated_notifier()

    assert_charged(result.id)
  end

  test "BareExitOutbound exit(:shutdown) is charged while the bound pid stays alive" do
    session_id = unique_session()
    incarnation = "inc"
    pid = receiver()
    :ok = SessionRoutes.bind(session_id, incarnation, pid, BareExitOutbound)

    assert {:error, {:receiver_exit, :shutdown}} =
             Delivery.deliver(outbound_delivery(session_id, incarnation, "shutdown"), nil)

    assert Process.alive?(pid)
  end

  test "BareExitOutbound exit(:shutdown) charges the queued row and does not postpone" do
    session_id = unique_session()
    incarnation = "inc"
    pid = receiver()
    :ok = SessionRoutes.bind(session_id, incarnation, pid, BareExitOutbound)
    result = enqueue_outbound(session_id, incarnation, "shutdown")
    start_isolated_notifier()

    assert_charged(result.id)
    assert Process.alive?(pid)
  end

  test "BareExitOutbound exit(:noproc) is charged while the bound pid stays alive" do
    session_id = unique_session()
    incarnation = "inc"
    pid = receiver()
    :ok = SessionRoutes.bind(session_id, incarnation, pid, BareExitOutbound)

    assert {:error, {:receiver_exit, :noproc}} =
             Delivery.deliver(outbound_delivery(session_id, incarnation, "noproc"), nil)

    assert Process.alive?(pid)
  end

  test "a raising outbound callback is not caught by Delivery" do
    session_id = unique_session()
    incarnation = "inc"
    pid = receiver()
    :ok = SessionRoutes.bind(session_id, incarnation, pid, RaisingOutbound)

    assert_raise RuntimeError, "outbound callback raised", fn ->
      Delivery.deliver(outbound_delivery(session_id, incarnation, "boom"), nil)
    end
  end

  test "a raising outbound callback charges the queued row through the worker" do
    session_id = unique_session()
    incarnation = "inc"
    pid = receiver()
    :ok = SessionRoutes.bind(session_id, incarnation, pid, RaisingOutbound)
    result = enqueue_outbound(session_id, incarnation, "boom")
    start_isolated_notifier()

    assert_charged(result.id)
  end

  test "the default receiver maps a non-gone crash to an uncharged closed session" do
    session_id = unique_session()
    incarnation = "inc"
    pid = start_temporary(BoomOnPush)
    :ok = SessionRoutes.bind(session_id, incarnation, pid)

    assert {:error, :closed_session} =
             Delivery.deliver(outbound_delivery(session_id, incarnation, "boom"), nil)
  end

  test "the default receiver postpones a non-gone crash without charging" do
    session_id = unique_session()
    incarnation = "inc"
    pid = start_temporary(BoomOnPush)
    :ok = SessionRoutes.bind(session_id, incarnation, pid)
    result = enqueue_outbound(session_id, incarnation, "boom")
    start_isolated_notifier()

    assert %{state: "pending", attempts: 0, postponements: postponements} =
             await_row(result.id, &uncharged_postponement?/1)

    assert postponements >= 1
  end

  test "S4 a missing binding is an uncharged closed session" do
    session_id = unique_session()

    assert {:error, :closed_session} =
             Delivery.deliver(outbound_delivery(session_id, "inc", "hello"), nil)
  end

  test "S4 a missing binding postpones the queued row without charging" do
    session_id = unique_session()
    result = enqueue_outbound(session_id, "inc", "hello")
    start_isolated_notifier()

    assert %{state: "pending", attempts: 0, postponements: postponements} =
             await_row(result.id, &uncharged_postponement?/1)

    assert postponements >= 1
  end

  test "S5 SlowOutbound returns {:error, :slow_client} unchanged" do
    session_id = unique_session()
    incarnation = "inc"
    pid = receiver()
    :ok = SessionRoutes.bind(session_id, incarnation, pid, SlowOutbound)

    assert {:error, :slow_client} =
             Delivery.deliver(outbound_delivery(session_id, incarnation, "hello"), nil)

    drain_receiver(pid)
    refute_received {:received, ^pid, _}
  end

  test "S5 SlowOutbound charges the queued row and does not postpone" do
    session_id = unique_session()
    incarnation = "inc"
    pid = receiver()
    :ok = SessionRoutes.bind(session_id, incarnation, pid, SlowOutbound)
    result = enqueue_outbound(session_id, incarnation, "hello")
    start_isolated_notifier()

    assert_charged(result.id)
    drain_receiver(pid)
    refute_received {:received, ^pid, _}
  end

  test "S5 exit(:timeout) while the pid stays alive is a charged receiver exit" do
    session_id = unique_session()
    incarnation = "inc"
    pid = receiver()
    :ok = SessionRoutes.bind(session_id, incarnation, pid, TimeoutExitOutbound)

    assert {:error, {:receiver_exit, :timeout}} =
             Delivery.deliver(outbound_delivery(session_id, incarnation, "hello"), nil)

    assert Process.alive?(pid)
  end

  test "S5 exit(:timeout) while the pid stays alive charges the queued row" do
    session_id = unique_session()
    incarnation = "inc"
    pid = receiver()
    :ok = SessionRoutes.bind(session_id, incarnation, pid, TimeoutExitOutbound)
    result = enqueue_outbound(session_id, incarnation, "hello")
    start_isolated_notifier()

    assert_charged(result.id)
    assert Process.alive?(pid)
  end

  test "S6 an inbound command is dispatched and a PidOutbound binding is not called" do
    parent = self()
    message_id = Ecto.UUID.generate()
    subscription_id = {:notifier_outbound_receiver, message_id}
    session_id = unique_session()
    pid = receiver()

    assert {:ok, ^subscription_id} =
             AlchemyCore.EventBus.subscribe(%{
               id: subscription_id,
               filter: %{type: :command, topic: :command},
               mode: :sync,
               handler: fn event ->
                 send(parent, {:queue_message_id, event.payload["queue_message_id"]})
                 :ok
               end
             })

    on_exit(fn -> AlchemyCore.EventBus.unsubscribe(subscription_id) end)

    assert :ok = SessionRoutes.bind(session_id, "inc", pid, PidOutbound)

    assert :ok =
             Delivery.deliver(
               %Delivery{
                 id: message_id,
                 direction: "inbound",
                 route_key: "commands",
                 sequence: 1,
                 message_type: :command,
                 payload: %{"verb" => "look"},
                 schema_version: 1,
                 session_id: nil,
                 incarnation: nil
               },
               nil
             )

    assert_receive {:queue_message_id, ^message_id}
    await_traces_delivered()
    drain_receiver(pid)
    refute_received {:received, _, _}
    refute_received {:trace, _, :call, {AlchemyCore.Connection, :push, _}}
  end

  test "a callback returning {:error, :closed_session} is an uncharged closed session" do
    session_id = unique_session()
    incarnation = "inc"
    pid = receiver()
    :ok = SessionRoutes.bind(session_id, incarnation, pid, ClosedSessionOutbound)

    assert {:error, :closed_session} =
             Delivery.deliver(outbound_delivery(session_id, incarnation, "hello"), nil)

    drain_receiver(pid)
    assert_received {:received, ^pid, :closed_session_invoked}
  end

  test "a callback returning {:error, :closed_session} postpones the queued row without charging" do
    session_id = unique_session()
    incarnation = "inc"
    pid = receiver()
    :ok = SessionRoutes.bind(session_id, incarnation, pid, ClosedSessionOutbound)
    result = enqueue_outbound(session_id, incarnation, "hello")
    start_isolated_notifier()

    assert_receive {:received, ^pid, :closed_session_invoked}, 5_000

    assert %{state: "pending", attempts: 0, postponements: postponements} =
             await_row(result.id, &uncharged_postponement?/1)

    assert postponements >= 1
  end

  test "an unsupported presentation does not invoke the bound outbound module" do
    session_id = unique_session()
    incarnation = "inc"
    pid = receiver()
    :ok = SessionRoutes.bind(session_id, incarnation, pid, RecordingOutbound)

    delivery = %{
      outbound_delivery(session_id, incarnation, "hello")
      | payload: %{"other" => "hello"}
    }

    assert {:error, :unsupported_presentation} = Delivery.deliver(delivery, nil)
    await_traces_delivered()
    drain_receiver(pid)
    refute_received {:received, ^pid, {:invoked, _}}
    refute_received {:trace, _, :call, {AlchemyCore.Connection, :push, _}}
  end

  test "S4 push/2's second argument accepts a {:data, name, payload} frame" do
    assert push_accepts_data_frame?(),
           "Alchemy.Outbound.push/2 does not accept {:data, _, _} (follow frame() into Alchemy.Data.t())"
  end

  test "regression an outbound double receives {:data, name, payload} unmodified" do
    frame = {:data, "Room.Info", %{"name" => "Plaza"}}
    assert :ok = RecordingOutbound.push(self(), frame)
    assert_receive {:invoked, ^frame}
  end

  test "S8 outbound and connection sources name no web modules and declare the behaviour" do
    outbound = File.read!(Path.expand("../lib/alchemy/outbound.ex", __DIR__))
    connection = File.read!(Path.expand("../lib/alchemy_core/connection.ex", __DIR__))

    for source <- [outbound, connection] do
      refute source =~ "Phoenix"
      refute source =~ "AlchemyWeb"
      refute source =~ "AlchemyRuntime"
    end

    assert {:push, 2} in Alchemy.Outbound.behaviour_info(:callbacks)

    behaviours =
      AlchemyCore.Connection.module_info(:attributes)
      |> Keyword.get_values(:behaviour)
      |> List.flatten()

    assert Alchemy.Outbound in behaviours
  end

  test "S10 delivery no longer names Connection.push or AlchemyCore.Connection" do
    source = File.read!(Path.expand("../lib/alchemy_core/notifier/delivery.ex", __DIR__))
    refute source =~ "Connection.push"
    refute source =~ "AlchemyCore.Connection"
  end

  defp start_isolated_notifier do
    start_notifier(
      name: {:via, Registry, {AlchemyCore.Registry, {__MODULE__, make_ref()}}},
      poll_interval_ms: 50,
      lease_ms: 5_000,
      receiver_timeout_ms: 2_000,
      retry_base_ms: 100,
      outbound_ttl_ms: 60_000,
      worker_count: 2
    )
  end

  defp enqueue_outbound(session_id, incarnation, text) do
    {:ok, result} =
      AlchemyCore.Notifier.enqueue(
        %{
          direction: :outbound,
          session_id: session_id,
          session_incarnation: incarnation,
          message_type: :presentation,
          payload: %{text: text},
          schema_version: 1
        },
        repo: Repo
      )

    result
  end

  defp outbound_delivery(session_id, incarnation, text) do
    %Delivery{
      id: Ecto.UUID.generate(),
      direction: "outbound",
      route_key: "session",
      sequence: 1,
      message_type: :presentation,
      payload: %{"text" => text},
      schema_version: 1,
      session_id: session_id,
      incarnation: incarnation
    }
  end

  defp open_connection do
    client =
      TestTransport.connect(
        handlers: [],
        session: AlchemyCore.TestSession,
        max_frame_bytes: 1_024,
        oversize_policy: :truncate,
        max_output_queue_bytes: 65_536,
        idle_timeout_ms: 60_000,
        negotiation_timeout_ms: 5_000
      )

    conn = TestTransport.conn_pid(client)
    stop_later(conn)
    stop_later(client)
    {client, conn}
  end

  defp receiver do
    parent = self()
    pid = spawn(fn -> forward(parent) end)
    stop_later(pid)
  end

  defp forward(parent) do
    receive do
      message ->
        send(parent, {:received, self(), message})
        forward(parent)
    end
  end

  defp start_temporary(module, arg \\ nil) do
    pid =
      start_supervised!(Supervisor.child_spec({module, arg}, id: make_ref(), restart: :temporary))

    stop_later(pid)
  end

  defp stop_later(pid) do
    on_exit(fn ->
      if is_pid(pid) and Process.alive?(pid), do: Process.exit(pid, :kill)
    end)

    pid
  end

  defp unique_session, do: "out-#{System.unique_integer([:positive])}"

  defp uncharged_postponement?(row) do
    row.state == "pending" and row.attempts == 0 and row.postponements >= 1
  end

  defp assert_charged(id) do
    assert %{state: "pending", attempts: attempts, postponements: 0} =
             await_row(id, &charged?/1)

    assert attempts >= 1
  end

  defp charged?(row) do
    row.state == "pending" and row.attempts >= 1 and row.postponements == 0
  end

  defp await_row(id, predicate, tries \\ 100) do
    %{rows: [[state, attempts, postponements]]} =
      Repo.query!(
        "SELECT state, attempts, postponements FROM notifier_messages WHERE id = $1",
        [id]
      )

    row = %{state: state, attempts: attempts, postponements: postponements}

    cond do
      predicate.(row) ->
        row

      tries <= 1 ->
        flunk("row did not reach expected state, last: #{inspect(row)}")

      true ->
        Process.sleep(50)
        await_row(id, predicate, tries - 1)
    end
  end

  defp await_lookup_error(session_id, incarnation) do
    await_until(fn -> SessionRoutes.lookup(session_id, incarnation) == :error end, 2_000)
  end

  defp await_lookup_receiver_error(session_id, incarnation) do
    await_until(fn -> SessionRoutes.lookup_receiver(session_id, incarnation) == :error end, 2_000)
  end

  defp await_until(fun, timeout_ms) do
    await_until(fun, timeout_ms, System.monotonic_time(:millisecond) + timeout_ms)
  end

  defp await_until(fun, timeout_ms, deadline) do
    if fun.() do
      :ok
    else
      if System.monotonic_time(:millisecond) >= deadline do
        flunk("condition was not met within #{timeout_ms}ms")
      else
        Process.sleep(10)
        await_until(fun, timeout_ms, deadline)
      end
    end
  end

  defp assert_recv_contains(client, text) do
    output = recv_until(client, text)
    assert output =~ text
    output
  end

  defp recv_until(client, text) do
    recv_until(client, text, System.monotonic_time(:millisecond) + 5_000, "")
  end

  defp recv_until(client, text, deadline, acc) do
    if String.contains?(acc, text) do
      acc
    else
      remaining = deadline - System.monotonic_time(:millisecond)

      if remaining <= 0 do
        flunk("transport output did not contain #{inspect(text)}, got #{inspect(acc)}")
      else
        case TestTransport.recv(client, min(remaining, 1_000)) do
          {:ok, bytes} ->
            recv_until(client, text, deadline, acc <> bytes)

          other ->
            flunk("transport recv failed: #{inspect(other)}, accumulated #{inspect(acc)}")
        end
      end
    end
  end

  # Delivery runs in a spawned worker. Trace messages and receiver forwards can
  # still be in flight after the queue row has settled, so absence checks wait
  # for both before reading the mailbox.
  defp await_traces_delivered do
    ref = :erlang.trace_delivered(:all)

    receive do
      {:trace_delivered, _, ^ref} -> :ok
    after
      5_000 -> flunk("timed out waiting for trace delivery")
    end
  end

  defp drain_receiver(pid) do
    ref = make_ref()
    send(pid, {:__drain__, ref})
    assert_receive {:received, ^pid, {:__drain__, ^ref}}, 1_000
  end

  # Local `frame()` and remote `Alchemy.Data.t()` hide the tuple. Built-in
  # remote types such as `String.t()` are skipped. A module with no typespecs,
  # or a type already visited, ends that branch.
  defp push_accepts_data_frame? do
    case Code.Typespec.fetch_callbacks(Alchemy.Outbound) do
      {:ok, callbacks} ->
        Enum.any?(callbacks, fn
          {{:push, 2}, specs} ->
            Enum.any?(specs, fn spec ->
              case second_argument(spec) do
                nil -> false
                argument -> contains_data?(argument, Alchemy.Outbound, MapSet.new())
              end
            end)

          _other ->
            false
        end)

      :error ->
        false
    end
  end

  defp second_argument({:type, _, :bounded_fun, [fun, _constraints]}), do: second_argument(fun)

  defp second_argument({:type, _, :fun, [{:type, _, :product, [_pid, second | _]}, _return]}),
    do: second

  defp second_argument(_other), do: nil

  defp contains_data?(nodes, module, seen) when is_list(nodes) do
    Enum.any?(nodes, &contains_data?(&1, module, seen))
  end

  defp contains_data?({:type, _, :tuple, [{:atom, _, :data} | _]}, _module, _seen), do: true

  defp contains_data?({:user_type, _, name, args}, module, seen) when is_list(args) do
    expand_type(module, name, length(args), seen)
  end

  defp contains_data?(
         {:remote_type, _, [{:atom, _, remote}, {:atom, _, name}, args]},
         _module,
         seen
       )
       when is_list(args) do
    if alchemy_type?(remote) do
      expand_type(remote, name, length(args), seen)
    else
      false
    end
  end

  defp contains_data?({:ann_type, _, [_var, type]}, module, seen) do
    contains_data?(type, module, seen)
  end

  defp contains_data?({:paren_type, _, [type]}, module, seen) do
    contains_data?(type, module, seen)
  end

  defp contains_data?({:type, _, _kind, args}, module, seen) when is_list(args) do
    contains_data?(args, module, seen)
  end

  defp contains_data?(_other, _module, _seen), do: false

  defp expand_type(module, name, arity, seen) do
    key = {module, name, arity}

    if MapSet.member?(seen, key) do
      false
    else
      case Code.Typespec.fetch_types(module) do
        {:ok, types} ->
          case find_type(types, name, arity) do
            nil -> false
            ast -> contains_data?(ast, module, MapSet.put(seen, key))
          end

        :error ->
          false
      end
    end
  end

  defp find_type(types, name, arity) do
    Enum.find_value(types, fn
      {kind, {^name, ast, args}}
      when kind in [:type, :typep, :opaque] and is_list(args) and length(args) == arity ->
        ast

      _other ->
        nil
    end)
  end

  defp alchemy_type?(module) when is_atom(module) do
    String.starts_with?(Atom.to_string(module), "Elixir.Alchemy.")
  end

  defp push_traces(acc \\ []) do
    receive do
      {:trace, _caller, :call, {AlchemyCore.Connection, :push, args}} ->
        push_traces([args | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
