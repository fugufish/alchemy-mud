defmodule AlchemyTelnet.NotifyCollector do
  @moduledoc false

  # Runs on a non-distributed :peer node and records every message sent to it.
  # Read it back only with :peer.call(peer, __MODULE__, :messages, [pid]).
  # The test process must never `send` to the collector pid: with no
  # distribution it decodes as a plain local pid in the parent and would hit
  # an unrelated process.

  def start do
    spawn(fn -> loop([]) end)
  end

  def messages(pid) when is_pid(pid) do
    ref = make_ref()
    send(pid, {:snapshot, self(), ref})

    receive do
      {^ref, messages} -> messages
    after
      1_000 -> exit(:notify_collector_silent)
    end
  end

  defp loop(acc) do
    receive do
      {:snapshot, from, ref} when is_pid(from) and is_reference(ref) ->
        send(from, {ref, Enum.reverse(acc)})
        loop(acc)

      message ->
        loop([message | acc])
    end
  end
end
