defmodule AlchemyCore.EntityEventRoutingTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EntityHelpers, as: H
  alias AlchemyCore.FixtureEntities.RecordingEntity

  test "S1 entity events are serial, ordered per submitter, and sequenced" do
    id = H.unique_id(:routing)
    active = :atomics.new(1, [])
    max = :atomics.new(1, [])
    H.attach!(id, RecordingEntity, %{test_pid: self(), active: active, max: max})
    parent = self()

    a = H.event(id, :a, %{block: true})
    spawn(fn -> send(parent, {:dispatch, :a, AlchemyCore.EventBus.dispatch(a)}) end)
    assert_receive {:handling, :a, server, 1, a_id}, 5_000

    assert {:ok, b_event} = AlchemyCore.EventBus.emit(H.event(id, :b))
    assert {:ok, c_event} = AlchemyCore.EventBus.emit(H.event(id, :c))
    spawn(fn -> send(parent, {:dispatch, :d, AlchemyCore.EventBus.dispatch(H.event(id, :d))}) end)

    refute_receive {:handling, _, _, _, _}, 50
    send(server, {:release, :a})

    seen =
      for _ <- 1..3 do
        assert_receive {:handling, label, ^server, seq, event_id}, 5_000
        {label, seq, event_id}
      end

    labels = [:a | Enum.map(seen, &elem(&1, 0))]
    assert Enum.sort(labels) == [:a, :b, :c, :d]
    assert Enum.find_index(labels, &(&1 == :b)) < Enum.find_index(labels, &(&1 == :c))
    assert [1 | Enum.map(seen, &elem(&1, 1))] == [1, 2, 3, 4]
    assert :atomics.get(max, 1) == 1

    assert_receive {:dispatch, :a, {:ok, %{id: ^a_id, seq: 1}, [{{:entity, ^id}, :a} | _]}}, 5_000
    assert_receive {:dispatch, :d, {:ok, %{seq: d_seq}, [{{:entity, ^id}, :d} | _]}}, 5_000
    assert d_seq in 2..4
    assert Enum.find(seen, &(elem(&1, 0) == :b)) |> elem(2) == b_event.id
    assert Enum.find(seen, &(elem(&1, 0) == :c)) |> elem(2) == c_event.id
  end
end
