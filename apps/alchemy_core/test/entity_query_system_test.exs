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

  describe "Alchemy.Systems attrs and errors" do
    test "raises when attrs supply :target" do
      id = H.unique_id(:target)
      attrs = Map.delete(H.event(id, :read, %{op: :read}), :target)

      assert_raise ArgumentError, fn ->
        Alchemy.Systems.emit_each([id], Map.put(attrs, :target, {:entity, id}))
      end

      assert_raise ArgumentError, fn ->
        Alchemy.Systems.emit_each([id], Keyword.new(Map.put(attrs, :target, {:entity, id})))
      end

      assert_raise ArgumentError, fn ->
        Alchemy.Systems.emit_each([id], fn id -> Map.put(attrs, :target, {:entity, id}) end)
      end
    end

    test "raises for attrs that are not a map, keyword list or 1-arity function" do
      id = H.unique_id(:invalid)

      assert_raise ArgumentError, fn -> Alchemy.Systems.emit_each([id], :not_attrs) end
      assert_raise ArgumentError, fn -> Alchemy.Systems.emit_each([id], [1, 2]) end
      assert_raise ArgumentError, fn -> Alchemy.Systems.emit_each([id], fn -> %{} end) end
      assert_raise ArgumentError, fn -> Alchemy.Systems.emit_each([id], fn _ -> :bad end) end
    end

    test "stops at the first emit error and returns the ids already sent" do
      [first, second, third] =
        for _ <- 1..3 do
          id = H.unique_id(:emit_error)
          H.attach!(id, RegenEntity, %{components: []})
          id
        end

      test_pid = self()

      attrs = fn id ->
        send(test_pid, {:attrs_for, id})
        valid = Map.delete(H.event(id, :read, %{op: :read}), :target)
        if id == second, do: Map.delete(valid, :type), else: valid
      end

      assert {:error, %Alchemy.Event.ValidationError{}, [^first]} =
               Alchemy.Systems.emit_each([first, second, third], attrs)

      assert_received {:attrs_for, ^first}
      assert_received {:attrs_for, ^second}
      refute_received {:attrs_for, ^third}
    end
  end
end
