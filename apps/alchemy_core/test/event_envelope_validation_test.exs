defmodule AlchemyCore.EventEnvelopeValidationTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EventBusHelpers, as: Helpers

  test "S1 and S2 Event.new rejects envelopes that must not be routed" do
    for {attrs, field, reason} <- invalid_envelopes() do
      assert {:error, error} = Helpers.event_new(attrs)
      assert_validation_error(error, field, reason)
    end
  end

  test "S1 and S2 dispatch rejects invalid envelopes before any handler runs" do
    parent = self()
    sync_id = Helpers.unique(:sub)
    async_id = Helpers.unique(:sub)

    assert {:ok, ^sync_id} =
             Helpers.subscribe(%{
               id: sync_id,
               filter: :all,
               mode: :sync,
               handler: fn event ->
                 send(parent, {:handled, sync_id, event})
                 :ok
               end
             })

    Helpers.on_exit_unsubscribe(sync_id)

    assert {:ok, ^async_id} =
             Helpers.subscribe(%{
               id: async_id,
               filter: :all,
               mode: :async,
               handler: fn event ->
                 send(parent, {:handled, async_id, event})
                 :ok
               end
             })

    Helpers.on_exit_unsubscribe(async_id)

    for {attrs, field, reason} <- invalid_envelopes() do
      assert {:error, error} = Helpers.dispatch(attrs)
      assert_validation_error(error, field, reason)
      refute_receive {:handled, ^sync_id, _}, 100
      refute_receive {:handled, ^async_id, _}, 100
    end
  end

  defp invalid_envelopes do
    valid = Helpers.envelope(%{})

    [
      {Map.delete(valid, :type), :type, {:missing, :type}},
      {Map.drop(valid, [:target, :topic]), :target_or_topic, {:missing, :target_or_topic}},
      {Map.put(valid, :topic, Helpers.unique(:topic)), :target_or_topic,
       {:conflict, [:target, :topic]}},
      {Map.put(valid, :schema_version, 999), :schema_version, {:unsupported, 999}}
    ]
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
