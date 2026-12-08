defmodule AlchemyCore.EntityQuerySystemTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EntityHelpers, as: H
  alias AlchemyCore.IndexFixtures.{GuardedHealth, RegenEntity, RegenSystem}
  alias AlchemyCore.TickSchedulerHelpers, as: Sched

  setup do
    Sched.attach_telemetry()
    :persistent_term.put({GuardedHealth, :test_pid}, self())
    on_exit(fn -> :persistent_term.erase({GuardedHealth, :test_pid}) end)
    %{ctx: Sched.start_scheduler(interval_ms: 100)}
  end

  test "S8 scheduled system emits to matching entity servers without foreign component writes", %{
    ctx: ctx
  } do
    assert Code.ensure_loaded?(Alchemy.Systems)

    matching =
      for _ <- 1..2 do
        id = H.unique_id(:regen)
        H.attach!(id, RegenEntity, %{components: [{GuardedHealth, %{hp: 10}}]})
        id
      end

    other = H.unique_id(:other)
    H.attach!(other, RegenEntity, %{components: []})
    system_id = H.unique_id(:regen_system)

    assert {:ok, ^system_id} =
             Sched.subscribe_system(ctx, %{
               id: system_id,
               module: RegenSystem,
               config: %{test_pid: self()}
             })

    Sched.tick(ctx)
    Sched.await_completion(ctx, system_id, 1)
    assert_receive {:regen_result, {:ok, sent_ids}}, 5_000
    assert MapSet.new(sent_ids) == MapSet.new(matching)

    for id <- matching do
      assert {:ok, _, [{{:entity, ^id}, %{health: %{hp: 11}}} | _]} =
               AlchemyCore.EventBus.dispatch(H.event(id, :read, %{op: :read}))
    end

    assert {:ok, _, [{{:entity, ^other}, state} | _]} =
             AlchemyCore.EventBus.dispatch(H.event(other, :read, %{op: :read}))

    assert state == %{}

    refute_receive {:foreign_write, _}, 0
  end
end
