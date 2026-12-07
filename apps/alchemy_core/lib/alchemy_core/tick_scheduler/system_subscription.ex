defmodule AlchemyCore.TickScheduler.SystemSubscription do
  @moduledoc """
  How a scheduled system meets the event bus.

  A system with id `id` receives `:system_tick` events targeted at
  `{:scheduled_system, id}` through one synchronous bus subscription filtered
  on that type and target. A runtime system's subscription id is
  `{:tick_scheduler, namespace, id}`.

  None of these functions run in the scheduler process: `install/2` and
  `remove/2` run in the caller of `subscribe_system`/`unsubscribe_system`,
  and `dispatch/3`, `teardown/1` and `reconcile/2` in dispatch-supervisor
  tasks, so a slow bus never stalls the tick cadence.
  """

  alias AlchemyCore.EventBus
  alias AlchemyCore.EventBus.{Subscription, Subscriptions}

  @tick_type :system_tick
  @source {:tick_scheduler, :default}

  @doc "The runtime bus subscription id of system `id` in `namespace`."
  def bus_id(namespace, id), do: {:tick_scheduler, namespace, id}

  @doc "The bus route that serializes system `id`'s ticks."
  def route(id), do: {:target, target(id)}

  @doc "The event attributes for tick `tick` of system `id`."
  def event(id, tick) do
    %{
      type: @tick_type,
      schema_version: 1,
      source: @source,
      target: target(id),
      payload: tick
    }
  end

  @doc """
  Installs the runtime bus subscription for `system`. A subscription already
  holding its namespaced id is an orphan from an earlier incarnation, so it
  is replaced rather than trusted. Exits when the bus is unavailable.
  """
  def install(namespace, system) do
    spec = spec(namespace, system)

    case EventBus.subscribe(spec) do
      {:ok, _id} ->
        :ok

      {:error, {:already_subscribed, bus_id}} ->
        _ = EventBus.unsubscribe(bus_id)

        with {:ok, _id} <- EventBus.subscribe(spec), do: :ok

      {:error, _reason} = error ->
        error
    end
  end

  @doc """
  Restores the runtime bus subscriptions of `systems`, run in a task for the
  scheduler. A subscription already installed with this system's exact
  filter, handler and config is kept; any other holder of the id is replaced.
  Returns `{:ok, subscriptions_pid}` for the scheduler to monitor, or
  `{:error, reason}` while the bus is unavailable.
  """
  def reconcile(namespace, systems) do
    case Process.whereis(Subscriptions) do
      nil ->
        {:error, :bus_unavailable}

      pid ->
        installed = Map.new(Subscriptions.snapshot().sync, &{&1.id, &1})

        with :ok <- remove_extras(namespace, systems, installed) do
          Enum.reduce_while(systems, {:ok, pid}, fn system, ok ->
            case ensure(namespace, system, installed) do
              :ok -> {:cont, ok}
              error -> {:halt, error}
            end
          end)
        end
    end
  catch
    :exit, reason -> {:error, reason}
  end

  # Subscriptions in this namespace whose system is no longer a member, for
  # example one a stale reconcile reinstalled after an unsubscribe.
  defp remove_extras(namespace, systems, installed) do
    members = MapSet.new(systems, &bus_id(namespace, &1.id))

    for {:tick_scheduler, ^namespace, _id} = bus_id <- Map.keys(installed),
        not MapSet.member?(members, bus_id) do
      EventBus.unsubscribe(bus_id)
    end

    :ok
  end

  defp ensure(namespace, system, installed) do
    spec = spec(namespace, system)

    case Map.get(installed, spec.id) do
      %Subscription{mode: :sync, filter: filter, handler: handler, config: config}
      when filter == spec.filter and handler == spec.handler and config == spec.config ->
        :ok

      _missing_or_foreign ->
        install(namespace, system)
    end
  end

  defp spec(namespace, system) do
    %{
      id: bus_id(namespace, system.id),
      filter: %{type: @tick_type, target: target(system.id)},
      mode: :sync,
      handler: system.module,
      config: system.config
    }
  end

  @doc "Removes system `id`'s runtime bus subscription, if the bus is reachable."
  def remove(namespace, id) do
    _ = EventBus.unsubscribe(bus_id(namespace, id))
    :ok
  catch
    :exit, _reason -> :ok
  end

  @doc """
  Dispatches one tick and reports `:ok`, `{:error, reason}`, or, when the
  route teardown after a timeout fails, `{:error, :timeout, {:teardown_failed,
  reason}}`. A dispatch that reached no handler is `{:error, :no_subscriber}`.
  """
  def dispatch(id, attrs, timeout) do
    case EventBus.dispatch(attrs, timeout: timeout) do
      {:ok, _event, []} ->
        {:error, :no_subscriber}

      {:ok, _event, _results} ->
        :ok

      {:error, :timeout} ->
        # The timed-out tick is still queued or running in the route; stop
        # it so it can never be handled behind a later tick.
        case teardown(id) do
          :ok -> {:error, :timeout}
          failed -> {:error, :timeout, failed}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "Stops system `id`'s route worker: `:ok` or `{:teardown_failed, reason}`."
  def teardown(id) do
    EventBus.stop_route(route(id))
  catch
    :exit, reason -> {:teardown_failed, reason}
  end

  defp target(id), do: {:scheduled_system, id}
end
