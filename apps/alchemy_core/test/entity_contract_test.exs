defmodule AlchemyCore.EntityContractTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EntityHelpers, as: H

  alias AlchemyCore.FixtureEntities.{
    ChildFailsStartEntity,
    FixtureChild,
    MissingAll,
    MissingHandleEvent,
    MissingInit,
    MissingTerminate,
    StopInitEntity
  }

  test "S5 every missing callback is reported before a child or registration exists" do
    cases = [
      {MissingInit, [{:init, 1}]},
      {MissingHandleEvent, [{:handle_event, 2}]},
      {MissingTerminate, [{:terminate, 2}]},
      {MissingAll, [{:init, 1}, {:handle_event, 2}, {:terminate, 2}]}
    ]

    for {module, missing} <- cases do
      id = H.unique_id(:invalid)
      H.attach_telemetry(self(), id)
      before_count = DynamicSupervisor.count_children(AlchemyCore.EntitySupervisor)

      assert {:error, %{__struct__: AlchemyCore.Entity.ContractError} = error} =
               apply(AlchemyCore.EntitySupervisor, :attach, [id, module, nil, []])

      assert error.module == module
      assert Enum.sort(error.missing) == Enum.sort(missing)
      message = Exception.message(error)
      assert message =~ inspect(module)

      for {name, arity} <- missing do
        assert message =~ "#{name}/#{arity}"
      end

      assert_no_leftovers(id, before_count)
    end

    id = H.unique_id(:not_loaded)
    H.attach_telemetry(self(), id)
    before_count = DynamicSupervisor.count_children(AlchemyCore.EntitySupervisor)

    missing_module =
      Module.concat(
        AlchemyCore.FixtureEntities,
        "NeverLoaded#{System.unique_integer([:positive])}"
      )

    assert {:error, %{__struct__: AlchemyCore.Entity.ContractError} = error} =
             apply(AlchemyCore.EntitySupervisor, :attach, [id, missing_module, nil, []])

    assert error.module == missing_module
    assert error.reason == :not_loaded
    assert_no_leftovers(id, before_count)
  end

  test "S5 failed first starts return the responsible child and leave nothing behind" do
    for {module, child, reason} <- [
          {StopInitEntity, AlchemyCore.Entity.Server, :nope},
          {ChildFailsStartEntity, FixtureChild, :child_nope}
        ] do
      id = H.unique_id(:failed_start)
      H.attach_telemetry(self(), id)
      before_count = DynamicSupervisor.count_children(AlchemyCore.EntitySupervisor)

      assert {:error, {:init_failed, {^child, ^reason}}} =
               apply(AlchemyCore.EntitySupervisor, :attach, [id, module, nil, []])

      assert_no_leftovers(id, before_count)
    end
  end

  defp assert_no_leftovers(id, before_count) do
    assert apply(AlchemyCore.EntitySupervisor, :status, [id]) == :not_found

    live_keys =
      Registry.select(AlchemyCore.Registry, [
        {{:"$1", :"$2", :"$3"}, [], [{{:"$1", :"$2"}}]}
      ])
      |> Enum.filter(fn {key, pid} ->
        is_tuple(key) and tuple_size(key) == 2 and elem(key, 1) == id and Process.alive?(pid)
      end)

    assert live_keys == []
    assert DynamicSupervisor.count_children(AlchemyCore.EntitySupervisor) == before_count
    refute_receive {:entity_telemetry, [:alchemy, :entity, :failed], _, %{entity_id: ^id}}, 50
  end
end
