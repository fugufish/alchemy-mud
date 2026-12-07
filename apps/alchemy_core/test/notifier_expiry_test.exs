defmodule AlchemyCore.NotifierExpiryTest do
  use AlchemyCore.NotifierCase, async: false

  defmodule Connection do
    use GenServer

    def start_link(parent), do: GenServer.start_link(__MODULE__, parent)
    def init(parent), do: {:ok, parent}

    def handle_call({:push, message}, _from, parent) do
      send(parent, {:replacement_push, message})
      {:reply, :ok, parent}
    end
  end

  @claimed_event [:alchemy, :notifier, :message, :claimed]
  @expired_event [:alchemy, :notifier, :message, :expired]

  test "closed outbound incarnation expires after repeated postponements without reaching replacement" do
    session_id = "session-#{System.unique_integer([:positive])}"
    old_incarnation = "old-#{System.unique_integer([:positive])}"
    new_incarnation = "new-#{System.unique_integer([:positive])}"

    old_route_key =
      "session:#{byte_size(session_id)}:#{session_id}:#{byte_size(old_incarnation)}:#{old_incarnation}"

    attrs = %{
      direction: :outbound,
      session_id: session_id,
      session_incarnation: old_incarnation,
      message_type: :presentation,
      payload: %{text: "hello"},
      schema_version: 1
    }

    handler_id = "expiry-#{System.unique_integer([:positive])}"

    :ok =
      :telemetry.attach_many(
        handler_id,
        [@claimed_event, @expired_event],
        fn event, measurements, metadata, parent ->
          send(parent, {:notifier_event, event, measurements, metadata})
        end,
        self()
      )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    {:ok, result} = AlchemyCore.Notifier.enqueue(attrs, repo: Repo)
    assert result.route_key == old_route_key

    {:ok, old_connection} =
      start_supervised(Supervisor.child_spec({Connection, self()}, id: :old_connection))

    old_ref = Process.monitor(old_connection)
    AlchemyCore.Notifier.SessionRoutes.bind(session_id, old_incarnation, old_connection)
    Process.exit(old_connection, :kill)
    assert_receive {:DOWN, ^old_ref, :process, ^old_connection, :killed}, 5_000

    {:ok, replacement} =
      start_supervised(Supervisor.child_spec({Connection, self()}, id: :replacement_connection))

    AlchemyCore.Notifier.SessionRoutes.bind(session_id, new_incarnation, replacement)

    assert %{rows: [["pending", 0, true]]} =
             Repo.query!(
               "SELECT state, attempts, expires_at > clock_timestamp() FROM notifier_messages WHERE id = $1",
               [result.id]
             )

    start_notifier(
      name: {:via, Registry, {AlchemyCore.Registry, {__MODULE__, make_ref()}}},
      poll_interval_ms: 100,
      lease_ms: 5_000,
      receiver_timeout_ms: 2_000,
      outbound_ttl_ms: 6_000
    )

    assert_receive {:notifier_event, @claimed_event, %{count: 1}, _}, 5_000
    assert_eventually_pending_with_no_attempts(result.id)
    assert_receive {:notifier_event, @expired_event, %{count: 1}, _}, 15_000

    assert %{rows: [["expired", 0]]} =
             Repo.query!("SELECT state, attempts FROM notifier_messages WHERE id = $1", [
               result.id
             ])

    refute_receive {:replacement_push, _message}, 300
  end

  defp assert_eventually_pending_with_no_attempts(id, tries \\ 50)

  defp assert_eventually_pending_with_no_attempts(_id, 0),
    do: flunk("row did not return to pending with zero attempts")

  defp assert_eventually_pending_with_no_attempts(id, tries) do
    case Repo.query!(
           "SELECT state, attempts, expires_at > clock_timestamp() FROM notifier_messages WHERE id = $1",
           [id]
         ) do
      %{rows: [["pending", 0, true]]} ->
        :ok

      _ ->
        Process.sleep(50)
        assert_eventually_pending_with_no_attempts(id, tries - 1)
    end
  end
end
