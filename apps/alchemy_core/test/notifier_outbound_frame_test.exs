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
end
