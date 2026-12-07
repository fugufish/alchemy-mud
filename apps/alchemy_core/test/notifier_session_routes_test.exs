defmodule AlchemyCore.NotifierSessionRoutesTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.Notifier.{Delivery, SessionRoutes}

  defmodule Connection do
    use GenServer

    def start_link(parent), do: GenServer.start_link(__MODULE__, parent)
    def init(parent), do: {:ok, parent}

    def handle_call({:push, frame}, _from, parent) do
      send(parent, {:push, self(), frame})
      {:reply, :ok, parent}
    end

    def handle_call({:unbind, session_id, incarnation}, _from, parent) do
      {:reply, SessionRoutes.unbind(session_id, incarnation), parent}
    end
  end

  defmodule ClosedConnection do
    use GenServer

    def start_link(_parent), do: GenServer.start_link(__MODULE__, nil)
    def init(_parent), do: {:ok, nil}
    def handle_call({:push, _frame}, _from, state), do: {:reply, {:error, :closed}, state}
  end

  defmodule DyingConnection do
    use GenServer

    def start_link(_parent), do: GenServer.start_link(__MODULE__, nil)
    def init(_parent), do: {:ok, nil}

    def handle_call({:push, _frame}, _from, state) do
      Process.exit(self(), :kill)
      {:reply, :ok, state}
    end
  end

  setup do
    session_id = "session-#{System.unique_integer([:positive])}"
    %{session_id: session_id}
  end

  test "the newest incarnation of a session replaces older ones on other connections", %{
    session_id: session_id
  } do
    old = start_conn()
    newest = start_conn()
    other = start_conn()
    other_id = session_id <> "-other"
    old_ref = Process.monitor(old)

    assert :ok = SessionRoutes.bind(session_id, "old", old)
    assert :ok = SessionRoutes.bind(other_id, "kept", other)
    assert :ok = SessionRoutes.bind(session_id, "new", newest)

    assert :error = SessionRoutes.lookup(session_id, "old")
    assert {:ok, ^newest} = SessionRoutes.lookup(session_id, "new")
    assert {:ok, ^other} = SessionRoutes.lookup(other_id, "kept")

    assert {:error, :closed_session} = deliver(session_id, "old", "stale")
    refute_received {:push, _, _}

    assert :ok = deliver(session_id, "new", "fresh")
    assert_receive {:push, ^newest, {:text, "fresh"}}
    refute_received {:push, ^old, _}
    refute_received {:push, ^other, _}

    Process.exit(old, :kill)
    assert_receive {:DOWN, ^old_ref, :process, ^old, :killed}, 1_000
    assert {:ok, ^newest} = SessionRoutes.lookup(session_id, "new")
    assert {:ok, ^other} = SessionRoutes.lookup(other_id, "kept")
  end

  test "a connection pid keeps one incarnation and a repeat bind is idempotent", %{
    session_id: session_id
  } do
    connection = start_conn()
    other = start_conn()
    other_id = session_id <> "-other"

    assert :ok = SessionRoutes.bind(session_id, "old", connection)
    assert :ok = SessionRoutes.bind(other_id, "kept", other)
    assert :ok = SessionRoutes.bind(session_id, "old", connection)
    assert {:error, :already_bound} = SessionRoutes.bind(session_id, "new", connection)
    assert {:error, :already_bound} = SessionRoutes.bind(other_id, "moved", connection)

    assert {:ok, ^connection} = SessionRoutes.lookup(session_id, "old")
    assert :error = SessionRoutes.lookup(session_id, "new")
    assert {:ok, ^other} = SessionRoutes.lookup(other_id, "kept")
    assert :error = SessionRoutes.lookup(other_id, "moved")

    assert :ok = deliver(session_id, "old", "original")
    assert_receive {:push, ^connection, {:text, "original"}}

    assert {:error, :closed_session} = deliver(session_id, "new", "rejected")
    refute_received {:push, _, _}
  end

  test "a connection that dies on push is a non-chargeable closed session", %{
    session_id: session_id
  } do
    connection = start_dying()
    assert :ok = SessionRoutes.bind(session_id, "inc", connection)
    assert {:ok, ^connection} = SessionRoutes.lookup(session_id, "inc")
    assert {:error, :closed_session} = deliver(session_id, "inc", "late")
    refute_received {:push, _, _}
  end

  test "a closed connection is not given an outbound message", %{session_id: session_id} do
    closed = start_closed()
    assert :ok = SessionRoutes.bind(session_id, "inc", closed)
    assert {:error, :closed_session} = deliver(session_id, "inc", "nope")
  end

  test "a live connection cannot take a new incarnation after unbind or replacement", %{
    session_id: session_id
  } do
    connection = start_conn()
    replacement = start_conn()

    assert :ok = SessionRoutes.bind(session_id, "a", connection)
    assert :ok = GenServer.call(connection, {:unbind, session_id, "a"})
    assert :error = SessionRoutes.lookup(session_id, "a")
    assert {:error, :already_bound} = SessionRoutes.bind(session_id, "b", connection)
    assert :error = SessionRoutes.lookup(session_id, "b")
    assert :ok = SessionRoutes.bind(session_id, "a", connection)
    assert {:ok, ^connection} = SessionRoutes.lookup(session_id, "a")

    assert :ok = SessionRoutes.bind(session_id, "c", replacement)
    assert :error = SessionRoutes.lookup(session_id, "a")
    assert {:ok, ^replacement} = SessionRoutes.lookup(session_id, "c")
    assert {:error, :superseded} = SessionRoutes.bind(session_id, "b", connection)
    assert {:ok, ^replacement} = SessionRoutes.lookup(session_id, "c")
    assert :error = SessionRoutes.lookup(session_id, "b")
  end

  test "a replaced holder of the same pair cannot steal the route back", %{
    session_id: session_id
  } do
    pid1 = start_conn()
    pid2 = start_conn()

    assert :ok = SessionRoutes.bind(session_id, "i", pid1)
    assert :ok = SessionRoutes.bind(session_id, "i", pid2)
    assert {:error, :superseded} = SessionRoutes.bind(session_id, "i", pid1)
    assert {:ok, ^pid2} = SessionRoutes.lookup(session_id, "i")
  end

  test "a superseded connection cannot reclaim its original pair", %{session_id: session_id} do
    pid1 = start_conn()
    pid2 = start_conn()

    assert :ok = SessionRoutes.bind(session_id, "a", pid1)
    assert :ok = SessionRoutes.bind(session_id, "b", pid2)
    assert {:error, :superseded} = SessionRoutes.bind(session_id, "a", pid1)
    assert {:ok, ^pid2} = SessionRoutes.lookup(session_id, "b")
    assert :error = SessionRoutes.lookup(session_id, "a")
  end

  test "a connection that unbound is superseded by a newer incarnation", %{
    session_id: session_id
  } do
    pid1 = start_conn()
    pid2 = start_conn()

    assert :ok = SessionRoutes.bind(session_id, "a", pid1)
    assert :ok = GenServer.call(pid1, {:unbind, session_id, "a"})
    assert :ok = SessionRoutes.bind(session_id, "b", pid2)
    assert {:error, :superseded} = SessionRoutes.bind(session_id, "a", pid1)
    assert {:ok, ^pid2} = SessionRoutes.lookup(session_id, "b")
  end

  test "a delayed unbind from a replaced connection keeps the replacement", %{
    session_id: session_id
  } do
    old = start_conn()
    replacement = start_conn()
    bystander = start_conn()
    other_id = session_id <> "-other"

    assert :ok = SessionRoutes.bind(session_id, "inc-1", old)
    assert :ok = SessionRoutes.bind(other_id, "inc", bystander)
    assert :ok = SessionRoutes.bind(session_id, "inc-1", replacement)

    assert :ok = GenServer.call(old, {:unbind, session_id, "inc-1"})
    assert :ok = SessionRoutes.unbind(session_id, "inc-1")
    assert {:ok, ^replacement} = SessionRoutes.lookup(session_id, "inc-1")
    assert {:ok, ^bystander} = SessionRoutes.lookup(other_id, "inc")

    assert :ok = GenServer.call(replacement, {:unbind, session_id, "inc-1"})
    assert :error = SessionRoutes.lookup(session_id, "inc-1")
    assert {:ok, ^bystander} = SessionRoutes.lookup(other_id, "inc")
  end

  test "DOWN removes only the exited binding", %{session_id: session_id} do
    dying = start_conn()
    survivor = start_conn()
    other_id = session_id <> "-other"
    assert :ok = SessionRoutes.bind(session_id, "inc", dying)
    assert :ok = SessionRoutes.bind(other_id, "inc", survivor)
    Process.exit(dying, :kill)

    assert :ok = await_lookup_error(session_id, "inc")
    assert {:ok, ^survivor} = SessionRoutes.lookup(other_id, "inc")

    assert {:error, :closed_session} = deliver(session_id, "inc", "late")
    refute_received {:push, ^survivor, _}
  end

  test "the inbound receiver exposes the queue message id for deduplication" do
    parent = self()
    message_id = Ecto.UUID.generate()
    subscription_id = {:notifier_session_routes, message_id}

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
  end

  defp start_conn do
    start_supervised!(
      Supervisor.child_spec({Connection, self()}, id: make_ref(), restart: :temporary)
    )
  end

  defp start_closed do
    start_supervised!(
      Supervisor.child_spec({ClosedConnection, self()}, id: make_ref(), restart: :temporary)
    )
  end

  defp start_dying do
    start_supervised!(
      Supervisor.child_spec({DyingConnection, self()}, id: make_ref(), restart: :temporary)
    )
  end

  defp await_lookup_error(session_id, incarnation) do
    deadline = System.monotonic_time(:millisecond) + 2_000
    await_lookup_error(session_id, incarnation, deadline)
  end

  defp await_lookup_error(session_id, incarnation, deadline) do
    case SessionRoutes.lookup(session_id, incarnation) do
      :error ->
        :ok

      other ->
        if System.monotonic_time(:millisecond) >= deadline do
          flunk(
            "lookup(#{inspect(session_id)}, #{inspect(incarnation)}) did not return :error within 2s, last result: #{inspect(other)}"
          )
        else
          receive do
          after
            10 -> :ok
          end

          await_lookup_error(session_id, incarnation, deadline)
        end
    end
  end

  defp deliver(session_id, incarnation, text) do
    Delivery.deliver(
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
      },
      nil
    )
  end
end
