defmodule AlchemyCore.EventBus.Route do
  @moduledoc """
  The worker for one event route, `{:target, target}` or `{:topic, topic}`.

  It is registered in `AlchemyCore.Registry` under `{#{inspect(__MODULE__)}, route}`
  and started `restart: :temporary` under the route supervisor. It handles one
  event at a time in mailbox order: it stamps `seq` (1, 2, ... within this
  worker's lifetime), runs the matching sync handlers in `{order, id}` order,
  stops at the first failure, and only after the whole chain succeeds enqueues
  the event to the matching async subscribers. `{:dispatch, event}` calls and
  `{:emit, event}` casts take the same path; only a call gets a reply.

  A handler failure never crashes the worker. It is reported with
  `[:alchemy, :event_bus, :handler, :failed]` telemetry and a warning log.
  """

  use GenServer, restart: :temporary

  require Logger

  alias AlchemyCore.EventBus.{HandlerError, Subscriber, Subscription, Subscriptions}

  @registry AlchemyCore.Registry

  @doc false
  def start_link(route) do
    GenServer.start_link(__MODULE__, route, name: via(route))
  end

  @doc "The `:via` name of the worker for `route`."
  def via(route), do: {:via, Registry, {@registry, {__MODULE__, route}}}

  @doc "The live worker for `route`, if any."
  @spec whereis(term()) :: pid() | nil
  def whereis(route) do
    case Registry.lookup(@registry, {__MODULE__, route}) do
      [{pid, _value}] -> pid
      [] -> nil
    end
  end

  @impl true
  def init(route), do: {:ok, %{route: route, seq: 0}}

  @impl true
  def handle_call({:dispatch, event}, _from, state) do
    {reply, state} = handle_event(event, state)
    {:reply, reply, state}
  end

  @impl true
  def handle_cast({:emit, event}, state) do
    {_reply, state} = handle_event(event, state)
    {:noreply, state}
  end

  defp handle_event(event, state) do
    seq = state.seq + 1
    event = %{event | seq: seq}
    {run_chain(event, []), %{state | seq: seq}}
  end

  # Runs the matching sync subscriptions after the already collected
  # `results`, then enqueues the event to the async subscribers.
  @doc false
  def run_chain(event, results) do
    {sync, async} = event |> Subscriptions.match() |> Enum.split_with(&(&1.mode == :sync))

    case run_sync(sync, event, Enum.reverse(results)) do
      {:ok, results} ->
        Enum.each(async, &Subscriber.enqueue(&1, event))
        {:ok, event, results}

      {:error, %HandlerError{} = error} ->
        report_failure(event, error)
        {:error, error}
    end
  end

  defp run_sync([], _event, acc), do: {:ok, Enum.reverse(acc)}

  defp run_sync([subscription | rest], event, acc) do
    case Subscription.invoke(subscription, event) do
      {:ok, value} -> run_sync(rest, event, [{subscription.id, value} | acc])
      {:error, error} -> {:error, error}
    end
  end

  defp report_failure(event, error) do
    :telemetry.execute(
      [:alchemy, :event_bus, :handler, :failed],
      %{count: 1},
      %{
        subscription_id: error.subscription_id,
        owner: error.owner,
        event_id: event.id,
        type: event.type,
        kind: error.kind,
        reason: error.reason
      }
    )

    Logger.warning(Exception.message(error))
  end
end
