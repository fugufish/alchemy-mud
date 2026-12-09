defmodule AlchemyCore.EventBus do
  @moduledoc """
  The in-memory event bus: validated `Alchemy.Event` envelopes, routed per
  target or topic to sync handlers and async subscribers.

  ## API

    * `dispatch/1,2` validates the attributes, routes the event, and waits for
      the sync handlers (default timeout 5 s, override with `timeout:`). It
      returns `{:ok, event, results}`, where `results` is
      `[{subscription_id, value}]` in run order, or
      `{:error, %Alchemy.Event.ValidationError{}}`,
      `{:error, %AlchemyCore.EventBus.HandlerError{}}`, `{:error, :timeout}`
      (the event may still be handled), `{:error, {:route_down, reason}}`, or
      `{:error, :nested_dispatch}` when called from inside a handler.
      For an entity target (`target: {:entity, entity_id}` with no topic), an
      absent entity returns `{:error, :entity_not_found}`, and an attached
      entity that is not ready returns `{:error, :entity_restarting}`. A
      timed out call returns `{:error, :timeout}`; the event may still be
      handled. If `handle_event/2` raises during dispatch, the entity server
      exits and the caller gets `{:error, :entity_restarting}` (or
      `{:error, :entity_not_found}` after give-up), not a `HandlerError`. A
      `GenServer.call/3` to the calling process propagates its `:calling_self`
      exit (for example, `dispatch/1` from `terminate/2`).
    * `emit/1` validates and casts the event to its route, returning
      `{:ok, event}`, a validation error, or `{:error, {:route_down, reason}}`
      when the route worker cannot be started (for example while the bus is
      restarting). It is the only way to submit from
      inside a handler. Sync handler failures of an emitted event are reported
      by telemetry and log only.
      For an entity target, an absent or restarting entity is dropped and
      counted, while `emit/1` still returns `{:ok, event}`. If the server dies
      immediately after lookup, the cast can be lost without a drop metric.
    * `subscribe/1` and `unsubscribe/1` manage runtime subscriptions (see
      `AlchemyCore.EventBus.Subscription` for the spec).
    * `install_plugin_handlers/1` replaces every plugin subscription.
    * `stop_route/1` stops the worker for `{:target, target}` or
      `{:topic, topic}`.
    * `current_event/0` is the event being handled by the calling process.

  ## Guarantees

    * Entity events use `target: {:entity, entity_id}` and no topic. They
      bypass route workers and run `Alchemy.Entity.handle_event/2` in the
      ready entity server. Matching sync subscriptions run there after
      `handle_event/2`. Dispatch results are
      `[{{:entity, entity_id}, reply} | sync_subscription_results]` inside
      the usual `{:ok, event, results}` tuple. The server mailbox serializes
      handling per entity and preserves each submitter's message order;
      `seq` counts entity events within one server incarnation and resets on
      restart. Route-worker sequence guarantees below apply only to non-entity
      routes.
      `stop_route/1` does not apply to entity events. Failures are isolated to
      that entity's branch as described in `AlchemyCore.EntitySupervisor`.
    * `[:alchemy, :entity, :failed]` has measurements `%{count: 1}` and
      metadata keys `entity_id`, `module`, `incarnation`, `subtree`,
      `failed_child`, `reason`, `restart_count`, `max_restarts`, and `action`.
      `incarnation` is the failed incarnation, starting at `1`; `restart_count`
      is cumulative over the entity's lifetime, not the sliding-window count.
      `subtree` lists child IDs in start order, ending with
      `AlchemyCore.Entity.Server`; `reason` is the observed exit reason or
      `{:start_failed, reason}`, `:publish_timeout`, or a raw early-exit reason.
      When `child_specs/1` returns an unusable result on a restart,
      `failed_child` is `:child_specs`, `subtree` is
      `[AlchemyCore.Entity.Server]` and `reason` is
      `{:start_failed, {:invalid_child_specs, reason}}`, with the same inner
      `reason` shapes as the attach error.
      `action` is `:restart` or
      `:give_up`. The initial attach failure is returned to the caller and
      does not emit this event.
    * `[:alchemy, :entity, :event, :dropped]` has measurements `%{count: 1}`
      and metadata keys `entity_id`, `reason`, `event_id`, and `type`. A drop
      is counted when lookup finds no ready server. A server death in the
      interval after lookup can lose a cast without a drop metric.

    * Validation happens before routing; an invalid envelope never reaches a
      handler and fires `[:alchemy, :event_bus, :event, :rejected]`.
    * A non-entity event's route is `{:target, target}` or `{:topic, topic}`.
      Each such route has one worker that handles events one at a time, so
      each submitter's events are handled in submission order. There is no
      order across routes. `seq` counts events within one route worker's
      lifetime only.
    * Sync handlers run in the route worker by ascending `{order, id}`. The
      first failure stops the chain, is returned to `dispatch/2`, emits
      `[:alchemy, :event_bus, :handler, :failed]`, and skips async delivery.
    * Async subscribers get the event after the sync chain succeeds. Delivery
      is in-memory and best effort: each subscriber holds at most its
      `queue_limit` events (default 1 000), and the newest event beyond that is
      dropped with `[:alchemy, :event_bus, :subscriber, :dropped]`. Events
      queued in a crashed or replaced subscriber are lost.
    * Inside a handler, `emit/1` sets `correlation_id` to the handled event's
      `correlation_id` and `causation_id` to its `id`; supplying either is a
      `{:set_by_bus, field}` validation error. A root event has
      `correlation_id == id` and `causation_id == nil`. A handler that spawns
      processes must pass the IDs from `current_event/0` explicitly.

  ## Supervision

  This module is a `:rest_for_one` supervisor of, in order, the subscriber
  supervisor, `AlchemyCore.EventBus.Subscriptions`, and the route supervisor.
  Both dynamic supervisors hold only `:temporary` children, so worker crashes
  never count against any supervisor's restart intensity. A crashing route
  worker is replaced on the next submission. A crashing subscriber is
  restarted by `Subscriptions` up to 3 times in 5 s and then disabled. If
  `Subscriptions` restarts, all route workers restart, runtime subscriptions
  are lost, and plugin subscriptions are restored. Route workers live until
  `stop_route/1` or a bus restart.
  """

  use Supervisor

  alias Alchemy.Event
  alias Alchemy.Event.ValidationError
  alias AlchemyCore.EntitySupervisor
  alias AlchemyCore.EventBus.{Route, Subscription, Subscriptions}

  @subscriber_supervisor AlchemyCore.EventBus.SubscriberSupervisor
  @route_supervisor AlchemyCore.EventBus.RouteSupervisor
  @default_timeout 5_000

  def start_link(opts) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    children = [
      Supervisor.child_spec({DynamicSupervisor, name: @subscriber_supervisor},
        id: @subscriber_supervisor
      ),
      %{id: Subscriptions, start: {Subscriptions, :start_link, [[]]}},
      Supervisor.child_spec({DynamicSupervisor, name: @route_supervisor}, id: @route_supervisor)
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  @doc """
  Validates `attrs`, routes the event and waits for its sync handlers.
  See the module documentation for the return values.
  """
  @spec dispatch(map() | keyword(), keyword()) ::
          {:ok, Event.t(), [{term(), term()}]}
          | {:error,
             ValidationError.t()
             | AlchemyCore.EventBus.HandlerError.t()
             | :timeout
             | :nested_dispatch
             | :entity_not_found
             | :entity_restarting
             | {:route_down, term()}}
  def dispatch(attrs, opts \\ []) do
    if current_event() do
      {:error, :nested_dispatch}
    else
      with {:ok, event} <- build(attrs) do
        call(event, Keyword.get(opts, :timeout) || @default_timeout)
      end
    end
  end

  @doc """
  Validates `attrs` and casts the event to its route without waiting.
  Inside a handler, the event's correlation and causation IDs are set from
  the handled event.

  Returns `{:error, {:route_down, reason}}` when the route worker cannot be
  started, for example while the bus is restarting. A cast to a worker that
  dies before handling it is lost.
  """
  @spec emit(map() | keyword()) ::
          {:ok, Event.t()} | {:error, ValidationError.t() | {:route_down, term()}}
  def emit(attrs) do
    with {:ok, event} <- build(attrs),
         :ok <- cast(route(event), event) do
      {:ok, event}
    end
  end

  @doc "Adds a runtime subscription. See `AlchemyCore.EventBus.Subscription`."
  @spec subscribe(map() | keyword()) :: {:ok, term()} | {:error, term()}
  defdelegate subscribe(spec), to: Subscriptions

  @doc "Removes a runtime subscription."
  @spec unsubscribe(term()) :: :ok | {:error, :not_found | :plugin_owned}
  defdelegate unsubscribe(id), to: Subscriptions

  @doc "Replaces every plugin subscription with the given `:event_handlers` registrations."
  @spec install_plugin_handlers([Alchemy.Plugin.Registration.t()]) :: :ok | {:error, term()}
  defdelegate install_plugin_handlers(registrations), to: Subscriptions

  @doc """
  Stops the worker for `{:target, target}` or `{:topic, topic}`, if running.
  Events already queued to it are lost; the next submission starts a new one.
  """
  @spec stop_route({:target, term()} | {:topic, atom()}) :: :ok
  def stop_route(route) do
    case Route.whereis(route) do
      nil -> :ok
      pid -> DynamicSupervisor.terminate_child(@route_supervisor, pid)
    end

    :ok
  end

  @doc "The event being handled by the calling process, or `nil`."
  @spec current_event() :: Event.t() | nil
  def current_event, do: Process.get(Subscription.context_key())

  defp build(attrs) do
    case attrs |> with_context(current_event()) |> new_event() do
      {:ok, event} ->
        {:ok, event}

      {:error, %ValidationError{} = error} ->
        :telemetry.execute(
          [:alchemy, :event_bus, :event, :rejected],
          %{count: 1},
          %{field: error.field, reason: error.reason, error: error}
        )

        {:error, error}
    end
  end

  defp new_event({:error, _error} = error), do: error
  defp new_event({:ok, attrs}), do: Event.new(attrs)

  defp with_context(attrs, nil), do: {:ok, attrs}

  defp with_context(attrs, %Event{} = cause) when is_list(attrs) do
    if Keyword.keyword?(attrs), do: with_context(Map.new(attrs), cause), else: {:ok, attrs}
  end

  defp with_context(attrs, %Event{} = cause) when is_map(attrs) do
    case Enum.find([:correlation_id, :causation_id], &Map.has_key?(attrs, &1)) do
      nil ->
        {:ok, Map.merge(attrs, %{correlation_id: cause.correlation_id, causation_id: cause.id})}

      field ->
        {:error, %ValidationError{field: field, reason: {:set_by_bus, field}}}
    end
  end

  defp with_context(attrs, _cause), do: {:ok, attrs}

  defp call(event, timeout), do: call(route(event), event, timeout)

  defp call({:entity, id}, event, timeout) do
    case EntitySupervisor.whereis(id) do
      nil ->
        {:error, entity_unavailable(id)}

      pid ->
        try do
          GenServer.call(pid, {:dispatch, event}, timeout)
        catch
          :exit, {:timeout, {GenServer, :call, _args}} ->
            {:error, :timeout}

          # Apart from `:timeout` and `:calling_self`, a call exits only with
          # the callee's death reason (`:noproc`, `{:nodedown, _}` or the
          # reason from its monitor), which may be any crash term.
          :exit, {reason, {GenServer, :call, _args}} when reason != :calling_self ->
            {:error, entity_unavailable(id)}
        end
    end
  end

  defp call(route, event, timeout) do
    with {:ok, pid} <- route_pid(route) do
      try do
        GenServer.call(pid, {:dispatch, event}, timeout)
      catch
        :exit, {:timeout, {GenServer, :call, _args}} -> {:error, :timeout}
        :exit, reason -> {:error, {:route_down, exit_reason(reason)}}
      end
    end
  end

  defp cast({:entity, id}, event) do
    case EntitySupervisor.whereis(id) do
      nil ->
        :telemetry.execute(
          [:alchemy, :entity, :event, :dropped],
          %{count: 1},
          %{entity_id: id, reason: entity_unavailable(id), event_id: event.id, type: event.type}
        )

      pid ->
        GenServer.cast(pid, {:emit, event})
    end

    :ok
  end

  defp cast(route, event) do
    with {:ok, pid} <- route_pid(route) do
      GenServer.cast(pid, {:emit, event})
    end
  end

  # Re-read after the server is gone: the branch outlives a restart.
  defp entity_unavailable(id) do
    case EntitySupervisor.status(id) do
      :not_found -> :entity_not_found
      _attached -> :entity_restarting
    end
  end

  defp route(%Event{topic: nil, target: {:entity, id}}), do: {:entity, id}
  defp route(%Event{topic: nil, target: target}), do: {:target, target}
  defp route(%Event{topic: topic}), do: {:topic, topic}

  # Registry.lookup/2 can return a dead pid until the partition handles its :EXIT.
  defp route_pid(route) do
    case Route.whereis(route) do
      nil -> start_route(route)
      pid -> if Process.alive?(pid), do: {:ok, pid}, else: start_route(route)
    end
  end

  # The route supervisor is absent while the bus restarts; starting a child
  # then exits with `:noproc`.
  defp start_route(route) do
    case DynamicSupervisor.start_child(@route_supervisor, {Route, route}) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:ok, pid}
      {:error, reason} -> {:error, {:route_down, reason}}
    end
  catch
    :exit, reason -> {:error, {:route_down, exit_reason(reason)}}
  end

  defp exit_reason({reason, {GenServer, :call, _args}}), do: reason
  defp exit_reason(reason), do: reason
end
