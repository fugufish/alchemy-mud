defmodule AlchemyCore.EventCorrelationCausationTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EventBusHelpers, as: Helpers

  test "S10 emit inside a handler copies correlation and sets causation to the cause" do
    parent = self()
    type_x = Helpers.unique(:type)
    type_y = Helpers.unique(:type)
    target_x = make_ref()
    target_y = make_ref()
    id_x = Helpers.unique(:sub)
    id_y = Helpers.unique(:sub)

    y_attrs = %{
      type: type_y,
      schema_version: 1,
      source: {:system, :handler},
      target: target_y,
      payload: %{}
    }

    assert {:ok, ^id_y} =
             Helpers.subscribe(%{
               id: id_y,
               filter: %{type: type_y, target: target_y},
               mode: :sync,
               handler: fn event ->
                 send(parent, {:y, event})
                 :ok
               end
             })

    Helpers.on_exit_unsubscribe(id_y)

    assert {:ok, ^id_x} =
             Helpers.subscribe(%{
               id: id_x,
               filter: %{type: type_x, target: target_x},
               mode: :sync,
               handler: fn event ->
                 send(parent, {:x, event})
                 send(parent, {:emit, Helpers.emit(y_attrs)})
                 :ok
               end
             })

    Helpers.on_exit_unsubscribe(id_x)

    assert {:ok, _event, _results} =
             Helpers.dispatch(Helpers.envelope(%{type: type_x, target: target_x, payload: %{}}))

    assert_receive {:x, x}
    assert_receive {:emit, {:ok, emitted}}
    assert_receive {:y, y}

    assert x.correlation_id == x.id
    assert x.causation_id == nil
    assert y.correlation_id == x.correlation_id
    assert y.causation_id == x.id
    assert emitted.correlation_id == x.correlation_id
    assert emitted.causation_id == x.id
  end

  test "S10 a handler cannot supply causation_id" do
    parent = self()
    type_x = Helpers.unique(:type)
    target_x = make_ref()
    id_x = Helpers.unique(:sub)

    caused = %{
      type: Helpers.unique(:type),
      schema_version: 1,
      source: {:system, :handler},
      target: make_ref(),
      causation_id: "caller-supplied",
      payload: %{}
    }

    assert {:ok, ^id_x} =
             Helpers.subscribe(%{
               id: id_x,
               filter: %{type: type_x},
               mode: :sync,
               handler: fn _event ->
                 send(parent, {:emit, Helpers.emit(caused)})
                 :ok
               end
             })

    Helpers.on_exit_unsubscribe(id_x)

    assert {:ok, _event, _results} =
             Helpers.dispatch(Helpers.envelope(%{type: type_x, target: target_x}))

    assert_receive {:emit, {:error, error}}
    assert_validation_error(error, :causation_id, {:set_by_bus, :causation_id})
  end

  test "S11 Event.new assigns a root correlation id and leaves causation empty" do
    assert {:ok, event} = Helpers.event_new(root_attrs())
    assert is_binary(event.id)
    assert event.id != ""
    assert event.correlation_id == event.id
    assert event.causation_id == nil
  end

  test "S11 dispatch assigns a root correlation id and leaves causation empty" do
    assert {:ok, event, _results} = Helpers.dispatch(root_attrs())
    assert event.correlation_id == event.id
    assert event.causation_id == nil
  end

  defp root_attrs do
    Helpers.envelope(%{type: Helpers.unique(:type), target: make_ref(), payload: %{}})
  end

  defp assert_validation_error(error, field, reason) do
    assert %{
             __struct__: Alchemy.Event.ValidationError,
             field: ^field,
             reason: ^reason
           } = error

    message = Exception.message(error)
    assert message =~ Atom.to_string(field) or message =~ inspect(field)
  end
end
