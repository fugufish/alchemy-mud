defmodule AlchemyCore.EventBusSyncHandlersTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EventBusHelpers, as: Helpers

  test "S4 sync handlers run in ascending order across contended trials" do
    parent = self()
    type = Helpers.unique(:type)
    target = make_ref()
    id_high = Helpers.unique(:sub)
    id_low = Helpers.unique(:sub)
    pressure = start_pressure(50)
    on_exit(fn -> Enum.each(pressure, &Process.exit(&1, :kill)) end)

    assert {:ok, ^id_high} =
             Helpers.subscribe(
               sync_spec(id_high, type, 20, fn ->
                 send(parent, {:ran, 20})
                 {:ok, 20}
               end)
             )

    Helpers.on_exit_unsubscribe(id_high)

    assert {:ok, ^id_low} =
             Helpers.subscribe(
               sync_spec(id_low, type, 10, fn ->
                 send(parent, {:ran, 10})
                 {:ok, 10}
               end)
             )

    Helpers.on_exit_unsubscribe(id_low)

    for trial <- 1..50 do
      assert {:ok, _event, results} =
               Helpers.dispatch(Helpers.envelope(%{type: type, target: target}))

      assert results == [{id_low, 10}, {id_high, 20}]
      assert receive_orders(trial) == [10, 20]
    end
  end

  test "S5 the first sync handler error stops the chain and skips async delivery" do
    parent = self()
    type = Helpers.unique(:type)
    target = make_ref()
    id_first = Helpers.unique(:sub)
    id_second = Helpers.unique(:sub)
    id_async = Helpers.unique(:sub)

    assert {:ok, ^id_first} =
             Helpers.subscribe(
               sync_spec(id_first, type, 0, fn ->
                 send(parent, {:ran, id_first})
                 {:error, :boom}
               end)
             )

    Helpers.on_exit_unsubscribe(id_first)

    assert {:ok, ^id_second} =
             Helpers.subscribe(
               sync_spec(id_second, type, 1, fn ->
                 send(parent, {:ran, id_second})
                 :ok
               end)
             )

    Helpers.on_exit_unsubscribe(id_second)

    assert {:ok, ^id_async} =
             Helpers.subscribe(%{
               id: id_async,
               filter: %{type: type},
               mode: :async,
               handler: fn event ->
                 send(parent, {:async, event})
                 :ok
               end
             })

    Helpers.on_exit_unsubscribe(id_async)

    assert {:error, error} = Helpers.dispatch(Helpers.envelope(%{type: type, target: target}))
    assert_handler_error(error, id_first, :error, :boom)
    assert_receive {:ran, ^id_first}
    refute_receive {:ran, ^id_second}, 100
    refute_receive {:async, _event}, 100
  end

  test "S5 a later sync handler raise is returned to dispatch" do
    parent = self()
    type = Helpers.unique(:type)
    target = make_ref()
    id_first = Helpers.unique(:sub)
    id_second = Helpers.unique(:sub)

    assert {:ok, ^id_first} =
             Helpers.subscribe(
               sync_spec(id_first, type, 0, fn ->
                 send(parent, {:ran, id_first})
                 :ok
               end)
             )

    Helpers.on_exit_unsubscribe(id_first)

    assert {:ok, ^id_second} =
             Helpers.subscribe(
               sync_spec(id_second, type, 1, fn ->
                 send(parent, {:ran, id_second})
                 raise "boom"
               end)
             )

    Helpers.on_exit_unsubscribe(id_second)

    assert {:error, error} = Helpers.dispatch(Helpers.envelope(%{type: type, target: target}))

    assert %{
             __struct__: AlchemyCore.EventBus.HandlerError,
             subscription_id: ^id_second,
             kind: :raise
           } =
             error

    assert inspect(error.reason) =~ "boom"
    assert is_list(error.stacktrace)
    assert_receive {:ran, ^id_first}
    assert_receive {:ran, ^id_second}
  end

  defp sync_spec(id, type, order, fun) do
    %{
      id: id,
      filter: %{type: type},
      mode: :sync,
      order: order,
      handler: fn _event -> fun.() end
    }
  end

  defp receive_orders(trial) do
    for _ <- 1..2 do
      receive do
        {:ran, order} -> order
      after
        0 -> flunk("trial #{trial} did not record both sync handlers")
      end
    end
  end

  defp start_pressure(count) do
    Enum.map(1..count, fn _ ->
      spawn(fn ->
        spin = fn spin -> spin.(spin) end
        spin.(spin)
      end)
    end)
  end

  defp assert_handler_error(error, subscription_id, kind, reason) do
    assert %{
             __struct__: AlchemyCore.EventBus.HandlerError,
             subscription_id: ^subscription_id,
             kind: ^kind,
             reason: ^reason
           } = error
  end
end
