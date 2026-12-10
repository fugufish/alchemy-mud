defmodule AlchemyCore.NotifierOutboundFrameTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.Notifier.{Delivery, SessionRoutes}

  defmodule Connection do
    use GenServer

    def start_link(parent), do: GenServer.start_link(__MODULE__, parent)
    def init(parent), do: {:ok, parent}

    def handle_call({:push, frame}, _from, parent) do
      send(parent, {:frame, frame})
      {:reply, :ok, parent}
    end
  end

  test "outbound text is queued as a transport frame and unsupported payload fails" do
    session_id = "frame-#{System.unique_integer([:positive])}"
    incarnation = "first"
    connection = start_supervised!({Connection, self()})
    :ok = SessionRoutes.bind(session_id, incarnation, connection)
    on_exit(fn -> SessionRoutes.unbind(session_id, incarnation) end)

    delivery = %Delivery{
      id: Ecto.UUID.generate(),
      direction: "outbound",
      route_key: "session:#{byte_size(session_id)}:#{session_id}:5:first",
      sequence: 1,
      message_type: :presentation,
      payload: %{"text" => "hello"},
      schema_version: 1,
      session_id: session_id,
      incarnation: incarnation
    }

    assert :ok = Delivery.deliver(delivery, nil)
    assert_receive {:frame, {:text, "hello"}}

    assert {:error, :unsupported_presentation} =
             Delivery.deliver(%{delivery | payload: %{"other" => "hello"}}, nil)

    refute_receive {:frame, _}
  end

  test "S5 a package presentation delivers {:data, name, payload}" do
    session_id = unique_session()
    incarnation = "first"
    connection = start_supervised!({Connection, self()})
    :ok = SessionRoutes.bind(session_id, incarnation, connection)
    on_exit(fn -> SessionRoutes.unbind(session_id, incarnation) end)

    payload = %{"name" => "Plaza"}

    assert :ok =
             Delivery.deliver(
               presentation(session_id, incarnation, %{
                 "package" => "Room.Info",
                 "data" => payload
               }),
               nil
             )

    assert_receive {:frame, {:data, "Room.Info", ^payload}}
  end

  test "regression one-segment, missing data, and unknown presentations stay unsupported" do
    session_id = unique_session()
    incarnation = "first"
    connection = start_supervised!({Connection, self()})
    :ok = SessionRoutes.bind(session_id, incarnation, connection)
    on_exit(fn -> SessionRoutes.unbind(session_id, incarnation) end)

    for payload <- [
          %{"package" => "Room", "data" => 1},
          %{"package" => 123, "data" => 1},
          %{"package" => "Room.Info"},
          %{"foo" => 1}
        ] do
      assert {:error, :unsupported_presentation} =
               Delivery.deliver(presentation(session_id, incarnation, payload), nil),
             inspect(payload)
    end

    refute_receive {:frame, _}
  end

  defp presentation(session_id, incarnation, payload) do
    %Delivery{
      id: Ecto.UUID.generate(),
      direction: "outbound",
      route_key: "session:#{byte_size(session_id)}:#{session_id}:5:#{incarnation}",
      sequence: 1,
      message_type: :presentation,
      payload: payload,
      schema_version: 1,
      session_id: session_id,
      incarnation: incarnation
    }
  end

  defp unique_session, do: "frame-#{System.unique_integer([:positive])}"
end
