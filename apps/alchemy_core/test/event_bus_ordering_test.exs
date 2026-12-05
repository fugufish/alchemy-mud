defmodule AlchemyCore.EventBusOrderingTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.EventBusHelpers, as: Helpers

  @submitters 10
  @events_per_submitter 100

  test "S3 one target handles each submitter's events in order and never overlaps" do
    parent = self()
    target = make_ref()
    type = Helpers.unique(:type)
    subscription_id = Helpers.unique(:sub)
    active = :atomics.new(1, [])
    overlap = :atomics.new(1, [])

    handler = fn event ->
      current = :atomics.add_get(active, 1, 1)

      try do
        if current > 1 do
          :atomics.add(overlap, 1, 1)
          raise "overlapping dispatch on #{inspect(target)}"
        end

        %{submitter: submitter, n: n} = event.payload
        send(parent, {:seen, submitter, n, event.seq})
        :ok
      after
        :atomics.sub(active, 1, 1)
      end
    end

    assert {:ok, ^subscription_id} =
             Helpers.subscribe(%{
               id: subscription_id,
               filter: %{type: type, target: target},
               mode: :sync,
               handler: handler
             })

    Helpers.on_exit_unsubscribe(subscription_id)

    tasks =
      for submitter <- 1..@submitters do
        Task.async(fn ->
          for n <- 1..@events_per_submitter do
            attrs =
              Helpers.envelope(%{
                type: type,
                target: target,
                payload: %{submitter: submitter, n: n}
              })

            assert {:ok, _event, _results} = Helpers.dispatch(attrs)
          end
        end)
      end

    Task.await_many(tasks, 60_000)
    seen = receive_seen(@submitters * @events_per_submitter, [])

    assert length(seen) == @submitters * @events_per_submitter
    assert :atomics.get(overlap, 1) == 0

    seen
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.each(fn {submitter, ns} ->
      assert ns == Enum.to_list(1..@events_per_submitter),
             "submitter #{submitter} was reordered: #{inspect(ns)}"
    end)

    assert Enum.map(seen, &elem(&1, 2)) == Enum.to_list(1..(@submitters * @events_per_submitter))
  end

  defp receive_seen(0, acc), do: Enum.reverse(acc)

  defp receive_seen(left, acc) do
    receive do
      {:seen, submitter, n, seq} -> receive_seen(left - 1, [{submitter, n, seq} | acc])
    after
      5_000 -> flunk("timed out waiting for ordered events, #{left} still missing")
    end
  end
end
