defmodule AlchemyCore.OutputQueueFinishTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.Connection.OutputQueue
  alias AlchemyCore.Transport.Handle

  defmodule RecordingAdapter do
    def send(%{pid: pid}, bytes) do
      Kernel.send(pid, {:adapter_send, IO.iodata_to_binary(bytes)})
      :ok
    end
  end

  defmodule Finishing do
    @trailer <<1, 2, 3>>

    def trailer, do: @trailer

    def transform(bytes, state), do: {["[", bytes, "]"], state}

    def finish(%{calls: calls, notify: notify} = state) do
      calls = calls + 1
      Kernel.send(notify, {:finished, calls})
      {state.trailer, %{state | calls: calls}}
    end
  end

  defmodule Other do
    def transform(bytes, state), do: {["<", bytes, ">"], state}
  end

  defp queue(limit \\ 1_024) do
    handle = %Handle{adapter: RecordingAdapter, ref: make_ref(), pid: self(), peer: nil}
    OutputQueue.new(handle, limit)
  end

  defp finishing(trailer \\ Finishing.trailer()),
    do: {Finishing, %{calls: 0, notify: self(), trailer: trailer}}

  test "clearing an installed transform finishes it once and sends the raw trailer" do
    {:ok, queue} = OutputQueue.set_transform(queue(), finishing())

    assert {:ok, queue} = OutputQueue.set_transform(queue, nil)
    assert queue.transform == nil
    assert_receive {:finished, 1}
    assert_receive {:adapter_send, <<1, 2, 3>>}

    queue = OutputQueue.sent(queue)
    assert {:ok, queue} = OutputQueue.set_transform(queue, nil)
    assert queue.transform == nil
    refute_receive {:finished, _}
    refute_receive {:adapter_send, _}
  end

  test "an empty trailer writes nothing" do
    {:ok, queue} = OutputQueue.set_transform(queue(), finishing([]))

    assert {:ok, queue} = OutputQueue.set_transform(queue, nil)
    assert OutputQueue.idle?(queue)
    assert_receive {:finished, 1}
    refute_receive {:adapter_send, _}
  end

  test "replacing a transform finishes the old module before storing the new one" do
    {:ok, queue} = OutputQueue.set_transform(queue(), finishing())

    assert {:ok, queue} = OutputQueue.set_transform(queue, {Other, nil})
    assert queue.transform == {Other, nil}
    assert_receive {:finished, 1}
    assert_receive {:adapter_send, <<1, 2, 3>>}

    queue = OutputQueue.sent(queue)
    assert {:ok, _queue} = OutputQueue.push(queue, "x")
    assert_receive {:adapter_send, "<x>"}
  end

  test "a transform without finish/1 is replaced without a trailer" do
    {:ok, queue} = OutputQueue.set_transform(queue(), {Other, nil})

    assert {:ok, queue} = OutputQueue.set_transform(queue, nil)
    assert queue.transform == nil
    refute_receive {:adapter_send, _}
  end

  test "a trailer past the limit overflows with the transform cleared and nothing sent" do
    {:ok, queue} = OutputQueue.set_transform(queue(4), finishing(<<0::64>>))

    assert {:overflow, queue} = OutputQueue.set_transform(queue, nil)
    assert queue.transform == nil
    assert_receive {:finished, 1}
    refute_receive {:finished, _}
    refute_receive {:adapter_send, _}
  end

  test "release_transform/1 finishes once and drops the trailer" do
    {:ok, queue} = OutputQueue.set_transform(queue(), finishing())

    queue = OutputQueue.release_transform(queue)
    assert queue.transform == nil
    assert OutputQueue.idle?(queue)
    assert_receive {:finished, 1}

    assert OutputQueue.release_transform(queue) == queue
    refute_receive {:finished, _}
    refute_receive {:adapter_send, _}
  end
end
