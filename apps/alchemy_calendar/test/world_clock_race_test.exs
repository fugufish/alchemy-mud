defmodule AlchemyCalendar.WorldClockRaceTest.BlockingStorage do
  @moduledoc false
  # Forwards to the real storage. While armed, the restore's locked row read
  # reports to the test, waits for `:release`, then fails as an unreachable
  # database does.

  @key {__MODULE__, :test_pid}

  def arm!(pid) do
    :persistent_term.put(@key, pid)
    ExUnit.Callbacks.on_exit(fn -> :persistent_term.erase(@key) end)
  end

  def lock_clock(world_id) do
    case :persistent_term.get(@key, nil) do
      nil ->
        AlchemyCalendar.WorldClock.Storage.lock_clock(world_id)

      test_pid ->
        :persistent_term.erase(@key)
        send(test_pid, {:restore_blocked, self()})

        receive do
          :release -> raise DBConnection.ConnectionError, "injected restore failure"
        end
    end
  end

  def unquote(:"$handle_undefined_function")(fun, args),
    do: apply(AlchemyCalendar.WorldClock.Storage, fun, args)
end

defmodule AlchemyCalendar.WorldClockRaceTest do
  use ExUnit.Case, async: false

  @moduletag :capture_log

  import WorldClockFixtures

  alias AlchemyCalendar.WorldClockRaceTest.BlockingStorage

  setup do
    :ok = checkout_shared!()
    {:ok, clock: fake_clock()}
  end

  test "a caller queued on a restoring worker gets the restore's storage error", %{
    clock: clock
  } do
    create_revision!("w-race")
    start_clocks!(clock, storage: BlockingStorage)
    view!(clock(:start_world, ["w-race", 1]))
    stop_clocks!()
    start_clocks!(clock, storage: BlockingStorage)

    BlockingStorage.arm!(self())
    starter = Task.async(fn -> clock(:now, ["w-race"]) end)
    assert_receive {:restore_blocked, worker}, 5_000

    # The registry already names the restoring worker, so this caller queues
    # its call on that pid instead of starting a restore of its own.
    queued = Task.async(fn -> clock(:now, ["w-race"]) end)
    wait_for_queued_call(worker)

    send(worker, :release)

    assert {:error, {:storage, %DBConnection.ConnectionError{}}} = Task.await(starter)
    assert {:error, {:storage, %DBConnection.ConnectionError{}}} = Task.await(queued)

    # Nothing was written, and the next call restores normally.
    assert now!("w-race").instant == 0
  end

  defp wait_for_queued_call(pid, attempts \\ 500) do
    case Process.info(pid, :messages) do
      {:messages, messages} when attempts > 0 ->
        if Enum.any?(messages, &match?({:"$gen_call", _, :now}, &1)) do
          :ok
        else
          receive do
          after
            10 -> wait_for_queued_call(pid, attempts - 1)
          end
        end

      other ->
        flunk("call was never queued on the restoring worker: #{inspect(other)}")
    end
  end
end
