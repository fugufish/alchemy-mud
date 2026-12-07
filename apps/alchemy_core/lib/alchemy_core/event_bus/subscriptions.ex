defmodule AlchemyCore.EventBus.Subscriptions do
  @moduledoc """
  Owner of the event bus subscription table and the async subscriber workers.

  The `:protected` named ETS table `#{inspect(__MODULE__)}` holds exactly one
  object, `{:snapshot, %{version: n, sync: [...], async: [...]}}`. `sync` is
  sorted by `{order, id}`. Every change (subscribe, unsubscribe, plugin
  install, disabling a failed subscriber) builds a complete new snapshot and
  publishes it with one `:ets.insert/2`, so a reader sees the whole old set or
  the whole new set. Failed subscriptions are left out. This process is the
  only writer; route workers read with `match/1` without calling it.

  Each async subscription runs in an `AlchemyCore.EventBus.Subscriber` worker
  started `restart: :temporary` under the subscriber supervisor. Every start
  is a new incarnation with a fresh `ref` and `:atomics` counter. This process
  monitors each worker. A `:normal` or `:shutdown` exit is ignored. Any other
  exit counts against the subscription's crash budget of 3 restarts in
  5 seconds: within it, the worker restarts as a new
  incarnation; beyond it, the subscription is marked `:failed`, dropped from
  the snapshot, and `[:alchemy, :event_bus, :subscriber, :disabled]` fires.

  A failed plugin subscription stays failed until the next
  `install_plugin_handlers/1` or bus restart. A failed runtime subscription
  stays failed until it is unsubscribed and subscribed again. Runtime
  subscriptions do not survive a restart of this process; plugin
  subscriptions are restored from the plugin registry.
  """

  use GenServer

  require Logger

  alias AlchemyCore.EventBus.{Subscriber, Subscription}

  @table __MODULE__
  @subscriber_supervisor AlchemyCore.EventBus.SubscriberSupervisor
  @max_restarts 3
  @restart_window_ms 5_000

  defstruct subscriptions: %{},
            workers: %{},
            monitors: %{},
            crashes: %{},
            version: 0,
            supervisor: @subscriber_supervisor

  @doc false
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Returns the active subscriptions matching `event`: the sync entries in run
  order, then the async entries. Reads the snapshot with one `:ets.lookup/2`
  and returns `[]` when the table does not exist.
  """
  @spec match(Alchemy.Event.t()) :: [Subscription.t()]
  def match(event) do
    %{sync: sync, async: async} = snapshot()

    Enum.filter(sync, &Subscription.matches?(&1, event)) ++
      Enum.filter(async, &Subscription.matches?(&1, event))
  end

  @doc "The current published snapshot."
  @spec snapshot() :: %{version: non_neg_integer(), sync: list(), async: list()}
  def snapshot do
    case :ets.whereis(@table) do
      :undefined ->
        empty_snapshot()

      tid ->
        try do
          case :ets.lookup(tid, :snapshot) do
            [{:snapshot, snapshot}] -> snapshot
            [] -> empty_snapshot()
          end
        rescue
          ArgumentError -> empty_snapshot()
        end
    end
  end

  @doc """
  Adds a runtime subscription from a spec (see `AlchemyCore.EventBus.Subscription`).
  Returns the caller's id.
  """
  @spec subscribe(map() | keyword()) :: {:ok, term()} | {:error, term()}
  def subscribe(spec), do: GenServer.call(__MODULE__, {:subscribe, spec})

  @doc "Removes a runtime subscription. Plugin subscriptions cannot be removed."
  @spec unsubscribe(term()) :: :ok | {:error, :not_found | :plugin_owned}
  def unsubscribe(id), do: GenServer.call(__MODULE__, {:unsubscribe, id})

  @doc """
  Replaces every plugin subscription with the given `:event_handlers`
  registrations. On any error nothing changes.
  """
  @spec install_plugin_handlers([Alchemy.Plugin.Registration.t()]) :: :ok | {:error, term()}
  def install_plugin_handlers(registrations) when is_list(registrations) do
    GenServer.call(__MODULE__, {:install_plugin_handlers, registrations}, :infinity)
  end

  @impl true
  def init(opts) do
    state = %__MODULE__{
      supervisor: Keyword.get(opts, :subscriber_supervisor, @subscriber_supervisor)
    }

    :ets.new(@table, [:named_table, :protected, :set, read_concurrency: true])
    terminate_leftover_workers(state.supervisor)

    case install(state, plugin_registrations()) do
      {:ok, state} -> {:ok, state}
      {:error, reason} -> {:stop, reason}
    end
  end

  @impl true
  def handle_call({:subscribe, spec}, _from, state) do
    with {:ok, subscription} <- Subscription.new(spec),
         :ok <- check_unique(state, subscription.id),
         :ok <- check_exclusive(Map.values(state.subscriptions), [subscription]),
         {:ok, state} <- add(state, subscription) do
      {:reply, {:ok, subscription.id}, publish(state)}
    else
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:unsubscribe, id}, _from, state) do
    case Map.fetch(state.subscriptions, id) do
      :error ->
        {:reply, {:error, :not_found}, state}

      {:ok, %Subscription{owner: owner}} when not is_nil(owner) ->
        {:reply, {:error, :plugin_owned}, state}

      {:ok, _subscription} ->
        state =
          %{state | subscriptions: Map.delete(state.subscriptions, id)}
          |> Map.update!(:crashes, &Map.delete(&1, id))
          |> publish()

        {:reply, :ok, stop_worker(state, id)}
    end
  end

  def handle_call({:install_plugin_handlers, registrations}, _from, state) do
    case install(state, registrations) do
      {:ok, state} -> {:reply, :ok, state}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_info({:DOWN, mref, :process, _pid, reason}, state) do
    case Map.pop(state.monitors, mref) do
      {nil, _monitors} ->
        {:noreply, state}

      {id, monitors} ->
        state = %{state | monitors: monitors, workers: Map.delete(state.workers, id)}

        if clean_exit?(reason),
          do: {:noreply, state},
          else: {:noreply, crashed(state, id, reason)}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  # Plugin install, in the order of the bus design: validate the whole set,
  # start the new workers, publish one snapshot, then stop the old workers.
  defp install(state, registrations) do
    {old_plugin, runtime} =
      state.subscriptions
      |> Map.values()
      |> Enum.split_with(&(not is_nil(&1.owner)))

    with {:ok, subscriptions} <- build_plugin_set(registrations),
         :ok <- check_exclusive(runtime, subscriptions),
         {:ok, started} <- start_all(state.supervisor, subscriptions) do
      # Old and new plugin subscriptions share ids, so forget the old workers
      # before tracking the new ones, and stop them only after publishing.
      old_ids = Enum.map(old_plugin, & &1.id)
      {state, old_pids} = Enum.reduce(old_ids, {state, []}, &forget_worker/2)
      subscriptions = Map.new(runtime ++ Enum.map(started, &elem(&1, 0)), &{&1.id, &1})

      state =
        %{state | subscriptions: subscriptions, crashes: Map.drop(state.crashes, old_ids)}
        |> track_all(started)
        |> publish()

      Enum.each(old_pids, &DynamicSupervisor.terminate_child(state.supervisor, &1))
      {:ok, state}
    end
  end

  defp build_plugin_set(registrations) do
    Enum.reduce_while(registrations, {:ok, [], MapSet.new()}, fn registration, {:ok, acc, ids} ->
      case Subscription.from_registration(registration) do
        {:ok, subscription} ->
          if MapSet.member?(ids, subscription.id),
            do: {:halt, {:error, {:duplicate_id, subscription.id}}},
            else: {:cont, {:ok, [subscription | acc], MapSet.put(ids, subscription.id)}}

        {:error, reason} ->
          {:halt, {:error, {:invalid_event_handler, registration_id(registration), reason}}}
      end
    end)
    |> case do
      {:ok, acc, _ids} -> {:ok, Enum.reverse(acc)}
      error -> error
    end
  end

  defp registration_id(%{owner: owner, key: key}), do: {:plugin, owner, key}
  defp registration_id(other), do: other

  # Starts a worker for every async subscription. On a failure, stops the
  # workers this call started and returns the error.
  defp start_all(supervisor, subscriptions) do
    Enum.reduce_while(subscriptions, {:ok, []}, fn subscription, {:ok, acc} ->
      case start_incarnation(supervisor, subscription) do
        {:ok, started} ->
          {:cont, {:ok, [started | acc]}}

        {:error, reason} ->
          Enum.each(acc, fn
            {_subscription, nil} -> :ok
            {_subscription, pid} -> DynamicSupervisor.terminate_child(supervisor, pid)
          end)

          {:halt, {:error, {:subscriber_start_failed, subscription.id, reason}}}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      error -> error
    end
  end

  defp start_incarnation(_supervisor, %Subscription{mode: :sync} = subscription),
    do: {:ok, {subscription, nil}}

  defp start_incarnation(supervisor, %Subscription{mode: :async} = subscription) do
    subscription = %{
      subscription
      | ref: make_ref(),
        counter: :atomics.new(1, signed: true),
        status: :active
    }

    case DynamicSupervisor.start_child(supervisor, {Subscriber, subscription}) do
      {:ok, pid} -> {:ok, {subscription, pid}}
      {:error, reason} -> {:error, reason}
      other -> {:error, other}
    end
  end

  defp add(state, subscription) do
    case start_incarnation(state.supervisor, subscription) do
      {:ok, {subscription, pid}} ->
        state = put_in(state.subscriptions[subscription.id], subscription)
        {:ok, track(state, subscription.id, pid)}

      {:error, reason} ->
        {:error, {:subscriber_start_failed, subscription.id, reason}}
    end
  end

  defp track_all(state, started) do
    Enum.reduce(started, state, fn {subscription, pid}, state ->
      track(state, subscription.id, pid)
    end)
  end

  defp track(state, _id, nil), do: state

  defp track(state, id, pid) do
    mref = Process.monitor(pid)

    %{
      state
      | workers: Map.put(state.workers, id, {pid, mref}),
        monitors: Map.put(state.monitors, mref, id)
    }
  end

  # Stops a subscription's worker. Call after publishing a snapshot that no
  # longer points at it.
  defp stop_worker(state, id) do
    {state, pids} = forget_worker(id, {state, []})
    Enum.each(pids, &DynamicSupervisor.terminate_child(state.supervisor, &1))
    state
  end

  # Demonitors a subscription's worker and collects its pid, without stopping it.
  defp forget_worker(id, {state, pids}) do
    case Map.pop(state.workers, id) do
      {nil, _workers} ->
        {state, pids}

      {{pid, mref}, workers} ->
        Process.demonitor(mref, [:flush])
        {%{state | workers: workers, monitors: Map.delete(state.monitors, mref)}, [pid | pids]}
    end
  end

  defp crashed(state, id, reason) do
    case Map.fetch(state.subscriptions, id) do
      {:ok, %Subscription{status: :active} = subscription} ->
        now = System.monotonic_time(:millisecond)

        crashes =
          [now | Map.get(state.crashes, id, [])]
          |> Enum.filter(&(now - &1 < @restart_window_ms))

        state = put_in(state.crashes[id], crashes)

        if length(crashes) > @max_restarts,
          do: disable(state, subscription, length(crashes), reason),
          else: restart(state, subscription, length(crashes), reason)

      _gone ->
        state
    end
  end

  defp restart(state, subscription, crashes, reason) do
    case start_incarnation(state.supervisor, subscription) do
      {:ok, {subscription, pid}} ->
        put_in(state.subscriptions[subscription.id], subscription)
        |> track(subscription.id, pid)
        |> publish()

      {:error, start_error} ->
        disable(state, subscription, crashes, {reason, {:restart_failed, start_error}})
    end
  end

  defp disable(state, subscription, crashes, reason) do
    failed = %{subscription | status: :failed, ref: nil, counter: nil}
    state = put_in(state.subscriptions[subscription.id], failed) |> publish()

    :telemetry.execute(
      [:alchemy, :event_bus, :subscriber, :disabled],
      %{count: 1},
      %{
        subscription_id: subscription.id,
        owner: subscription.owner,
        crashes: crashes,
        reason: reason
      }
    )

    Logger.error(
      "event subscriber #{inspect(subscription.id)} disabled after #{crashes} crashes " <>
        "in #{@restart_window_ms} ms: #{inspect(reason)}"
    )

    state
  end

  defp publish(state) do
    version = state.version + 1

    {sync, async} =
      state.subscriptions
      |> Map.values()
      |> Enum.filter(&(&1.status == :active))
      |> Enum.split_with(&(&1.mode == :sync))

    snapshot = %{
      version: version,
      sync: Subscription.sort_sync(sync),
      async: Enum.sort_by(async, & &1.id)
    }

    true = :ets.insert(@table, {:snapshot, snapshot})
    %{state | version: version}
  end

  defp check_unique(state, id) do
    if Map.has_key?(state.subscriptions, id),
      do: {:error, {:already_subscribed, id}},
      else: :ok
  end

  # Fails when two of `new`, or one of `new` and one of `existing`, share a
  # non-nil exclusive key.
  defp check_exclusive(existing, new) do
    taken = for %Subscription{exclusive: key} when not is_nil(key) <- existing, do: key

    Enum.reduce_while(new, {:ok, MapSet.new(taken)}, fn
      %Subscription{exclusive: nil}, acc ->
        {:cont, acc}

      %Subscription{exclusive: key}, {:ok, taken} ->
        if MapSet.member?(taken, key),
          do: {:halt, {:error, {:exclusive_conflict, key}}},
          else: {:cont, {:ok, MapSet.put(taken, key)}}
    end)
    |> case do
      {:ok, _taken} -> :ok
      error -> error
    end
  end

  defp clean_exit?(:normal), do: true
  defp clean_exit?(:shutdown), do: true
  defp clean_exit?({:shutdown, _reason}), do: true
  defp clean_exit?(_reason), do: false

  defp terminate_leftover_workers(supervisor) do
    if Process.whereis(supervisor) do
      supervisor
      |> DynamicSupervisor.which_children()
      |> Enum.each(fn
        {_id, pid, _type, _modules} when is_pid(pid) ->
          DynamicSupervisor.terminate_child(supervisor, pid)

        _restarting ->
          :ok
      end)
    end
  end

  # Ordinary plugin handlers plus the synthetic handlers of plugin scheduled
  # systems, built by the same converter plugin startup uses.
  defp plugin_registrations do
    AlchemyCore.PluginRegistry.all(:event_handlers) ++
      AlchemyCore.TickScheduler.SystemSubscription.plugin_handlers(
        AlchemyCore.PluginRegistry.all(:scheduled_systems)
      )
  end

  defp empty_snapshot, do: %{version: 0, sync: [], async: []}
end
