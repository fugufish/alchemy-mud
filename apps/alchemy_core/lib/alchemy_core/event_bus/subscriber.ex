defmodule AlchemyCore.EventBus.Subscriber do
  @moduledoc """
  The worker for one async subscription incarnation.

  `AlchemyCore.EventBus.Subscriptions` starts it under the subscriber
  supervisor with `restart: :temporary`, passing a subscription whose `ref`
  and `:atomics` counter are fresh for this incarnation. The worker registers
  in `AlchemyCore.Registry` under `{#{inspect(__MODULE__)}, ref}`. Its `init/1`
  only stores the subscription: it never touches the counter and never calls
  `Subscriptions`, which may be waiting in `start_child/2` for it.

  The counter holds the events queued for this incarnation plus the one in
  progress. Route workers enqueue with `enqueue/2`, which resolves the worker
  (`resolve/1`) and then does a bounded increment and send (`deliver/3`). An
  event beyond `queue_limit`, or for a worker that is not registered, is
  dropped with `[:alchemy, :event_bus, :subscriber, :dropped]` telemetry.

  A handler failure emits `[:alchemy, :event_bus, :subscriber, :failed]`
  telemetry and an error log, and the worker continues with the next event.
  """

  use GenServer, restart: :temporary

  require Logger

  alias AlchemyCore.EventBus.Subscription

  @registry AlchemyCore.Registry

  @doc false
  def start_link(%Subscription{mode: :async, ref: ref, counter: counter} = subscription)
      when is_reference(ref) and is_reference(counter) do
    GenServer.start_link(__MODULE__, subscription, name: via(ref))
  end

  @doc "The `:via` name of the incarnation registered under `ref`."
  def via(ref), do: {:via, Registry, {@registry, {__MODULE__, ref}}}

  @doc """
  Resolves the live worker for a snapshot entry's incarnation.
  """
  @spec resolve(Subscription.t()) :: {:ok, pid()} | :error
  def resolve(%{ref: ref}) when is_reference(ref) do
    case Registry.lookup(@registry, {__MODULE__, ref}) do
      [{pid, _value}] -> {:ok, pid}
      [] -> :error
    end
  end

  def resolve(_entry), do: :error

  @doc """
  Increments the entry's counter and sends `event` to `pid` when the result
  is within `queue_limit`. Otherwise undoes the increment and drops the event.
  """
  @spec deliver(Subscription.t(), pid(), Alchemy.Event.t()) :: :ok | {:error, :full}
  def deliver(%Subscription{counter: counter, queue_limit: limit} = entry, pid, event) do
    in_flight = :atomics.add_get(counter, 1, 1)

    if in_flight <= limit do
      send(pid, {:event, event})
      :ok
    else
      queue_len = :atomics.sub_get(counter, 1, 1)
      dropped(entry, event, :full, queue_len)
      {:error, :full}
    end
  end

  @doc """
  Enqueues `event` for the entry's current incarnation: `resolve/1`, then
  `deliver/3`. Drops it with `reason: :unavailable` when no worker is registered.
  """
  @spec enqueue(Subscription.t(), Alchemy.Event.t()) :: :ok | {:error, :full | :unavailable}
  def enqueue(%Subscription{} = entry, event) do
    case resolve(entry) do
      {:ok, pid} ->
        deliver(entry, pid, event)

      :error ->
        dropped(entry, event, :unavailable, queue_len(entry))
        {:error, :unavailable}
    end
  end

  @impl true
  def init(%Subscription{} = subscription), do: {:ok, subscription}

  @impl true
  def handle_info({:event, event}, subscription) do
    case Subscription.invoke(subscription, event) do
      {:ok, _value} -> :ok
      {:error, error} -> report_failure(subscription, event, error)
    end

    :atomics.sub(subscription.counter, 1, 1)
    {:noreply, subscription}
  end

  def handle_info(_message, subscription), do: {:noreply, subscription}

  defp report_failure(subscription, event, error) do
    :telemetry.execute(
      [:alchemy, :event_bus, :subscriber, :failed],
      %{count: 1},
      %{
        subscription_id: subscription.id,
        owner: subscription.owner,
        event_id: event.id,
        type: event.type,
        kind: error.kind,
        reason: error.reason
      }
    )

    Logger.error(Exception.message(error))
  end

  defp dropped(entry, event, reason, queue_len) do
    :telemetry.execute(
      [:alchemy, :event_bus, :subscriber, :dropped],
      %{count: 1, queue_len: queue_len},
      %{
        subscription_id: entry.id,
        owner: entry.owner,
        event_id: event.id,
        type: event.type,
        limit: entry.queue_limit,
        reason: reason
      }
    )
  end

  defp queue_len(%Subscription{counter: counter}) when is_reference(counter),
    do: :atomics.get(counter, 1)

  defp queue_len(_entry), do: 0
end
