defmodule AlchemyCore.TickScheduler do
  @moduledoc """
  The game loop: a monotonic, fixed-interval tick scheduler.

  Cadence comes from an injected clock (`AlchemyCore.TickScheduler.Clock`)
  in its monotonic domain. Each wakeup handles the current deadline token
  only, increments the tick number by one, and anchors the next deadline to
  the previous intended one. A late wakeup skips every missed deadline slot
  (reported once by skipped telemetry without `system_id`). Logical
  `game_time_ms` still advances by those slots, so tick numbers stay
  contiguous while game time tracks the intended elapsed shard time and can
  run ahead of `number * interval_ms` after missed global slots.

  The interval is fixed for the scheduler; a system's divisor decides how
  often it is eligible. Tests measure a real-timer mean over 100 ticks within
  ±30% as a CI tolerance, not a per-tick service guarantee; virtual-clock
  deadlines are exact. One scheduler serves one simulation shard (`:default`)
  per VM; multi-node leadership is out of scope.

  Scheduled systems have a positive `divisor`; a system is eligible on
  tick `n` when `rem(n, divisor) == 0`. A system has at most one delivery in
  flight and no pending tick queue. An eligible tick it cannot take is
  withheld and reported as one skipped event tagged with a reason. A
  non-eligible tick has no outcome. Scheduler-generated pending messages stay
  bounded by `3 + 2 * active_system_count` (one cadence timer, at most one
  bus monitor notification and one bus-reconciliation retry, plus one task
  result and one monitor slot per system); cleanup retries reuse a system's
  slot. The bound excludes external API calls.

  ## Delivery

  Each eligible tick of an idle system is dispatched through
  `AlchemyCore.EventBus.dispatch/2` (with `timeout: dispatch_timeout_ms`) in
  a task under `AlchemyCore.TickScheduler.DispatchSupervisor`; handlers never
  run in the scheduler. The event has `type: :system_tick`,
  `schema_version: 1`, `source: {:tick_scheduler, :default}`,
  `target: {:scheduled_system, id}` and payload `%{number, game_time_ms,
  scheduled_at_ms}`. `number` starts at 1, `scheduled_at_ms` is the intended
  monotonic deadline, and `game_time_ms` is intended elapsed shard time.

  The system stays busy until the scheduler has consumed the task's result
  and `:DOWN`. A timed-out dispatch, or a dispatch task that died without a
  result, has its route stopped by a supervised task before the system is
  idle again, so a stale tick is never handled behind a newer one; a failed
  teardown is retried every interval. A failed or timed-out tick is not
  retried, and other systems keep ticking.

  ## Subscriptions

  The scheduler process never calls the event bus subscription server.
  `subscribe_system/2` reserves the id with the scheduler, installs the bus
  subscription in the caller's process, then activates the system; a
  reserved system gets no ticks, so no tick is dispatched before its
  subscription exists. `unsubscribe_system/2` first stops the scheduler
  dispatching to the system, then removes the bus subscription in the
  caller. Only runtime systems can be unsubscribed. The id is refused
  (`{:error, {:draining, id}}`) until that removal is done: the caller holds
  it with a monitored lease and releases it after removing the
  subscription; if the caller dies first, the id is released and a
  reconcile removes any subscription left behind. A system unsubscribed with
  work in flight is also draining until that dispatch or the cleanup that
  stops its route finishes. While draining, it gets no ticks, skipped events,
  completion lag, or `:system, :failed` telemetry. A reservation is identified
  by a token; if the id was unsubscribed (and perhaps reserved again) before
  activation, the stale caller gets `{:error, :stale_reservation}`. If another
  system owns the id, the bus is reconciled to that owner's subscription; if
  no system owns it, the caller removes the subscription it just installed,
  holding the id with a lease the same way.

  The scheduler traps exits only so that shutdown removes its runtime bus
  subscriptions: an exit from its supervisor stops it, while an exit from
  any other linked process is ignored (a non-`:normal` one is logged), so
  tick numbering is not reset.

  Plugin systems are declared by `:scheduled_systems` registrations, whose
  metadata uses `:every` (positive integer, default 1) and optional
  `:config`; runtime specs call the same divisor `:divisor`. Plugin systems
  are activated at plugin startup and restored after a bus restart by
  `AlchemyCore.EventBus.Subscriptions.init/1`; their bus subscription ids use
  `{:plugin, owner, {:scheduled_system, key}}`. Runtime bus subscription ids
  are `{:tick_scheduler, namespace, id}` and are reconciled by this
  scheduler after a bus restart.

  Reconciliation after a bus restart or a `:no_subscriber` dispatch runs in
  one task at a time under the dispatch supervisor. It makes this
  scheduler's runtime subscriptions match the membership it was given, and
  its result only counts if membership has not changed since (a generation
  fence); otherwise it runs again. While it runs, runtime ticks are withheld
  with reason `:reconciling`.

  ## Options

    * `:interval_ms` - positive integer; defaults to the `:interval_ms` of
      `config :alchemy_core, AlchemyCore.TickScheduler`.
    * `:clock` - `{module, state}`; defaults to
      `{AlchemyCore.TickScheduler.Clock.System, nil}`.
    * `:name` - registered name, default `AlchemyCore.TickScheduler`;
      `nil` starts an unnamed instance.
    * `:dispatch_timeout_ms` - positive integer, default `5_000`.

  The clock module implements `monotonic_ms/1` and `send_at/4`, and receives
  the same state for both. The production clock reads
  `System.monotonic_time(:millisecond)` and uses
  `Process.send_after(..., abs: true)`; it never reads wall-clock time.

  ## Telemetry

  Metadata always holds `shard: :default` and `tick_number`.

    * `[:alchemy, :tick_scheduler, :tick, :duration]` - `%{duration_ms: n}`,
      once per wakeup.
    * `[:alchemy, :tick_scheduler, :tick, :lag]` - `%{lag_ms: n}`, once per
      wakeup (`max(0, actual - intended deadline)`) and, with `system_id`,
      once per system dispatch completion (`max(0, completion -
      scheduled_at_ms)`), after that system is idle again. The per-system
      event is emitted after the task result, its `:DOWN`, any route cleanup,
      and clearing busy. Draining systems emit no completion lag.
    * `[:alchemy, :tick_scheduler, :tick, :skipped]` - `%{count: n}`, once
      per withheld eligible delivery (with `system_id` and `reason`:
      `:busy`, `:cleanup_pending`, `:reconciling` or
      `:dispatch_unavailable`) or once for missed global deadline slots
      (without `system_id`; `count` is the number of slots). Draining systems
      receive no ticks and emit no skipped events.
    * `[:alchemy, :tick_scheduler, :system, :failed]` - `%{count: 1}`, with
      `system_id` and `reason`, for a dispatch that failed, timed out or
      reached no handler (`:no_subscriber`). The tick is not retried. Draining
      systems emit no failure telemetry for their in-flight work.

  ## Restart

  A scheduler restart resets `tick_number` and `game_time_ms` to zero, so
  the next tick is number 1. Plugin systems are reloaded from
  `AlchemyCore.PluginRegistry`; runtime systems are not restored. Tick
  persistence is out of scope and belongs with durable delivery work
  (issue #22).
  """

  use GenServer, restart: :permanent

  require Logger

  alias AlchemyCore.EventBus.Subscriptions
  alias AlchemyCore.PluginRegistry
  alias AlchemyCore.TickScheduler.{Clock, DispatchSupervisor, SystemSubscription}

  @default_clock {AlchemyCore.TickScheduler.Clock.System, nil}
  @default_dispatch_timeout_ms 5_000
  @shard :default

  @duration_event [:alchemy, :tick_scheduler, :tick, :duration]
  @lag_event [:alchemy, :tick_scheduler, :tick, :lag]
  @skipped_event [:alchemy, :tick_scheduler, :tick, :skipped]
  @failed_event [:alchemy, :tick_scheduler, :system, :failed]

  @typedoc """
  A system's delivery phase. Only `:idle` may receive a tick; `:installing`
  (reserved, bus subscription not yet confirmed) is never eligible; the
  others withhold eligible ticks with the matching skip reason:

    * `{:dispatching, work}` - a dispatch task (including a timeout cleanup
      inside it) is in flight: `:busy`.
    * `{:cleaning, work}` - a scheduler-started cleanup task is in flight:
      `:cleanup_pending`.
    * `{:retry, work}` - a cleanup retry timer is outstanding:
      `:cleanup_pending`.

  `work` holds the tick being delivered (`tick_number`, `scheduled_at_ms`),
  the task `ref` and its `result` (`nil` until received), the retry `token`,
  and the `failure` to report once cleanup completes.
  """
  @type phase :: :installing | :idle | {:dispatching | :cleaning | :retry, map()}

  @type system_id :: term()

  @type system :: %{
          id: system_id(),
          module: module(),
          divisor: pos_integer(),
          config: term(),
          origin: :runtime | :plugin,
          phase: phase(),
          draining: boolean(),
          reservation: reference() | nil
        }

  ## Public API

  @doc """
  Starts the scheduler. The options are described in the module. `:interval_ms`
  falls back to `config :alchemy_core, AlchemyCore.TickScheduler, interval_ms:
  ...`; without either, startup fails with `{:invalid_option, :interval_ms,
  nil}`.
  """
  def start_link(opts \\ []) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    gen_opts = if name, do: [name: name], else: []
    GenServer.start_link(__MODULE__, Keyword.put(opts, :name, name), gen_opts)
  end

  @doc """
  Subscribes a runtime system. The spec holds a unique `:id`, a handler
  `:module` implementing `Alchemy.EventHandler`, a positive `:divisor`
  (default 1) and an optional `:config`. The same value is called `:every`
  in a plugin's `:scheduled_systems` metadata.

  The bus subscription is installed in the calling process between
  reserving the id and activating the system; the scheduler never calls the
  bus subscription server. Returns `{:error, {:draining, id}}` while an
  unsubscribed system with that id still has work in flight. If the id is
  unsubscribed (and perhaps reserved again) before activation completes,
  returns `{:error, :stale_reservation}`. If another system owns the id, the
  bus is reconciled to that owner's subscription; if no system owns it, the
  caller removes the subscription it just installed.
  """
  @spec subscribe_system(map(), GenServer.server()) :: {:ok, system_id()} | {:error, term()}
  def subscribe_system(spec, server \\ __MODULE__) do
    with {:ok, namespace, system, token} <- GenServer.call(server, {:reserve_system, spec}) do
      complete_reservation(
        server,
        namespace,
        system,
        token,
        install_from_caller(namespace, system)
      )
    end
  end

  @doc false
  # The caller's half of subscribe_system/2 after its bus install: activate
  # (or cancel) the reservation identified by `token`. If the reservation went
  # stale (the id was unsubscribed, and maybe reserved again, meanwhile), the
  # scheduler either reconciles the id for its current owner, or reports it
  # unowned and the caller removes the subscription it installed.
  def complete_reservation(server, namespace, system, token, bus) do
    request =
      case bus do
        {:error, _reason} -> {:cancel_system, system.id, token}
        _installed -> {:activate_system, system.id, token, bus}
      end

    case {GenServer.call(server, request), bus} do
      {:ok, {:error, _reason} = error} ->
        error

      {:ok, _installed} ->
        {:ok, system.id}

      {{:error, :stale_reservation, {:unowned, lease}}, bus} ->
        # The id is held for this removal, so no new subscriber can have its
        # subscription undone by it.
        unless match?({:error, _reason}, bus), do: SystemSubscription.remove(namespace, system.id)
        release_id(server, system.id, lease)
        {:error, :stale_reservation}

      {{:error, :stale_reservation, :owned}, _bus} ->
        {:error, :stale_reservation}
    end
  end

  @doc """
  Removes the runtime system `id`: the scheduler stops dispatching to it,
  then its bus subscription is removed in the calling process. A tick still
  in flight for it reports no completion, and the id stays draining until
  that work finishes. The id is also held while the bus subscription is
  being removed, so a concurrent `subscribe_system/2` of it returns
  `{:error, {:draining, id}}` rather than having its new subscription
  removed. Only runtime systems can be removed; a plugin system follows
  manifest activation, and an unknown id returns `{:error, :not_found}`.
  """
  @spec unsubscribe_system(system_id(), GenServer.server()) :: :ok | {:error, :not_found}
  def unsubscribe_system(id, server \\ __MODULE__) do
    with {:ok, namespace, lease} <- GenServer.call(server, {:unsubscribe_system, id}) do
      SystemSubscription.remove(namespace, id)
      release_id(server, id, lease)
    end
  end

  # Ends a removal lease once the caller has removed the bus subscription.
  defp release_id(server, id, lease) do
    GenServer.call(server, {:release_id, id, lease})
    :ok
  end

  # :ok, :unavailable when the bus cannot be reached (the scheduler then
  # reconciles), or {:error, reason} for a rejected subscription.
  defp install_from_caller(namespace, system) do
    SystemSubscription.install(namespace, system)
  catch
    :exit, _reason -> :unavailable
  end

  @doc """
  Replaces this scheduler's plugin systems with the systems declared by
  `registrations` (validated `:scheduled_systems` registrations). Repeating
  it is idempotent, and runtime systems are untouched. A system with work in
  flight keeps it; a removed one drains first. The scheduler makes no bus
  call: plugin subscriptions are installed by plugin startup and restored by
  `AlchemyCore.EventBus.Subscriptions` itself.
  """
  @spec activate_plugin_systems([Alchemy.Plugin.Registration.t()], GenServer.server()) :: :ok
  def activate_plugin_systems(registrations, server \\ __MODULE__),
    do: GenServer.call(server, {:activate_plugin_systems, registrations})

  ## GenServer

  @impl true
  def init(opts) do
    config = Application.get_env(:alchemy_core, __MODULE__, [])

    with {:ok, interval} <-
           positive(:interval_ms, Keyword.get(opts, :interval_ms, config[:interval_ms])),
         {:ok, timeout} <-
           positive(
             :dispatch_timeout_ms,
             Keyword.get(opts, :dispatch_timeout_ms, @default_dispatch_timeout_ms)
           ),
         {:ok, clock} <- validate_clock(Keyword.get(opts, :clock, @default_clock)) do
      # Exit signals become terminate/2, which removes bus subscriptions.
      Process.flag(:trap_exit, true)
      name = Keyword.get(opts, :name)
      start_ms = Clock.monotonic_ms(clock)

      state = %{
        clock: clock,
        interval_ms: interval,
        dispatch_timeout_ms: timeout,
        name: name,
        # Runtime bus subscription ids are {:tick_scheduler, namespace, id}.
        namespace: name || make_ref(),
        start_ms: start_ms,
        # The last emitted tick number; the first tick is 1.
        tick: 0,
        # Intended deadline of the next wakeup and its slot index, so game
        # time is slot * interval_ms even after skipped slots.
        deadline: start_ms + interval,
        slot: 1,
        timer_token: nil,
        # :ready, or :reconciling while runtime bus subscriptions are restored.
        bus: :ready,
        bus_pid: nil,
        bus_monitor: nil,
        # The one reconciliation slot: nil, {:timer, token} or
        # {:task, ref, generation}.
        bus_retry: nil,
        # Another reconciliation was requested while a task was running.
        reconcile_again: false,
        # Bumped on every membership change; a reconcile result taken from an
        # older generation is not trusted and reconciliation runs again.
        generation: 0,
        systems: %{},
        # Task monitor refs (dispatch or cleanup) => system id.
        refs: %{},
        # Monitors of subscribe_system callers between reserve and activate.
        reservations: %{},
        # Removal leases: monitor ref of the caller removing an id's bus
        # subscription => {id, lease token}. A leased id cannot be reserved.
        leases: %{}
      }

      # After a restart, plugin systems come back from the registry (empty
      # before plugin startup, which then activates them).
      state = replace_plugin_systems(state, PluginRegistry.all(:scheduled_systems))
      {:ok, state |> watch_bus() |> arm()}
    else
      {:error, reason} -> {:stop, reason}
    end
  end

  @impl true
  def handle_call({:reserve_system, spec}, {caller, _tag}, state) do
    with {:ok, system} <- validate_spec(spec),
         :ok <- ensure_new(state, system.id) do
      mref = Process.monitor(caller)
      token = make_ref()

      state =
        %{state | reservations: Map.put(state.reservations, mref, system.id)}
        |> put_system(%{system | phase: :installing, reservation: token})
        |> bump()

      {:reply, {:ok, state.namespace, system, token}, state}
    else
      {:error, _} = error -> {:reply, error, state}
    end
  end

  def handle_call({:activate_system, id, token, bus}, from, state) do
    case state.systems do
      %{^id => %{phase: :installing, reservation: ^token} = system} ->
        state =
          state
          |> drop_reservation(id)
          |> put_system(%{system | phase: :idle, reservation: nil})
          |> bump()

        state = if bus == :unavailable, do: reconcile_bus(state), else: state
        {:reply, :ok, state}

      _ ->
        stale_reservation(state, id, from)
    end
  end

  def handle_call({:cancel_system, id, token}, from, state) do
    case state.systems do
      %{^id => %{phase: :installing, reservation: ^token}} ->
        {:reply, :ok, state |> drop_reservation(id) |> delete_system(id) |> bump()}

      _ ->
        stale_reservation(state, id, from)
    end
  end

  def handle_call({:activate_plugin_systems, registrations}, _from, state) do
    {:reply, :ok, replace_plugin_systems(state, registrations)}
  end

  def handle_call({:unsubscribe_system, id}, {caller, _tag}, state) do
    case state.systems do
      %{^id => %{origin: :runtime, draining: false, phase: phase}}
      when phase in [:idle, :installing] ->
        state = state |> drop_reservation(id) |> delete_system(id) |> bump()
        {lease, state} = grant_lease(state, id, caller)
        {:reply, {:ok, state.namespace, lease}, state}

      %{^id => %{origin: :runtime, draining: false} = system} ->
        # Work is in flight: keep a tombstone until it (or the cleanup that
        # stops its route) finishes, so a new subscription cannot queue a
        # tick behind a stale one.
        state = state |> put_system(%{system | draining: true}) |> bump()
        {lease, state} = grant_lease(state, id, caller)
        {:reply, {:ok, state.namespace, lease}, state}

      _ ->
        {:reply, {:error, :not_found}, state}
    end
  end

  # The caller has removed the bus subscription it held the id for.
  def handle_call({:release_id, id, lease}, _from, state) do
    case Enum.find(state.leases, fn {_mref, held} -> held == {id, lease} end) do
      {mref, _held} ->
        Process.demonitor(mref, [:flush])
        {:reply, :ok, %{state | leases: Map.delete(state.leases, mref)}}

      nil ->
        {:reply, {:error, :not_found}, state}
    end
  end

  @impl true
  def handle_info({:tick_deadline, token}, %{timer_token: token} = state) do
    {:noreply, wakeup(state)}
  end

  def handle_info({:tick_deadline, _stale}, state), do: {:noreply, state}

  # A task's result; its :DOWN follows.
  def handle_info({ref, result}, state) when is_reference(ref) and is_map_key(state.refs, ref) do
    id = Map.fetch!(state.refs, ref)
    {kind, work} = state.systems[id].phase
    {:noreply, put_phase(state, id, {kind, %{work | result: {:ok, result}}})}
  end

  def handle_info({ref, result}, %{bus_retry: {:task, ref, generation}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, reconciled(%{state | bus_retry: nil}, result, generation)}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, state)
      when is_map_key(state.refs, ref) do
    {id, refs} = Map.pop(state.refs, ref)
    state = %{state | refs: refs}
    {:noreply, task_down(state, id, state.systems[id].phase, reason)}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{bus_retry: {:task, ref, _gen}} = state) do
    # The reconcile task died without a result.
    {:noreply, arm_bus_retry(%{state | bus_retry: nil})}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{bus_monitor: ref} = state) do
    state = %{state | bus_pid: nil, bus_monitor: nil}
    {:noreply, reconcile_bus(state)}
  end

  def handle_info({:DOWN, mref, :process, _pid, _reason}, state)
      when is_map_key(state.reservations, mref) do
    # The subscribe_system caller died before activating its system.
    {id, reservations} = Map.pop(state.reservations, mref)
    {:noreply, %{state | reservations: reservations} |> delete_system(id) |> bump()}
  end

  def handle_info({:DOWN, mref, :process, _pid, _reason}, state)
      when is_map_key(state.leases, mref) do
    # A caller died while removing an id's bus subscription. Release the id
    # and let a reconcile remove any subscription it left behind (this
    # scheduler's ids that are not members).
    state = %{state | leases: Map.delete(state.leases, mref)} |> bump()
    {:noreply, reconcile_bus(state)}
  end

  def handle_info({:cleanup_retry, id, token}, state) do
    case state.systems do
      %{^id => %{phase: {:retry, %{token: ^token} = work}}} ->
        {:noreply, start_cleanup(state, id, work)}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info({:bus_retry, token}, %{bus_retry: {:timer, token}} = state) do
    {:noreply, start_reconcile(%{state | bus_retry: nil})}
  end

  # Trapping exits only so terminate/2 runs on shutdown: an exit from the
  # parent stops the server (gen_server handles it before handle_info/2).
  # The scheduler links nothing itself (tasks are async_nolink), so an exit
  # from any other linked process must not stop it and reset tick numbers.
  def handle_info({:EXIT, _pid, :normal}, state), do: {:noreply, state}

  def handle_info({:EXIT, pid, reason}, state) do
    Logger.warning(
      "tick scheduler: ignoring exit #{inspect(reason)} from linked process #{inspect(pid)}"
    )

    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  # Best effort and non-blocking: the removal runs in its own process.
  @impl true
  def terminate(_reason, state) do
    namespace = state.namespace
    ids = for {id, %{origin: :runtime}} <- state.systems, do: id

    if ids != [] do
      spawn(fn -> Enum.each(ids, &SystemSubscription.remove(namespace, &1)) end)
    end

    :ok
  end

  ## Cadence

  defp wakeup(state) do
    now = Clock.monotonic_ms(state.clock)
    intended = state.deadline
    number = state.tick + 1
    interval = state.interval_ms
    # Every slot at or before `now` after the intended one is missed.
    missed = max(0, div(now - intended, interval))

    tick = %{
      number: number,
      game_time_ms: state.slot * interval,
      scheduled_at_ms: intended
    }

    meta = %{shard: @shard, tick_number: number}
    :telemetry.execute(@lag_event, %{lag_ms: max(0, now - intended)}, meta)
    if missed > 0, do: :telemetry.execute(@skipped_event, %{count: missed}, meta)

    state =
      %{
        state
        | tick: number,
          deadline: intended + (missed + 1) * interval,
          slot: state.slot + missed + 1
      }
      |> deliver(tick)
      |> arm()

    duration = max(0, Clock.monotonic_ms(state.clock) - now)
    :telemetry.execute(@duration_event, %{duration_ms: duration}, meta)
    state
  end

  # One current timer: a fresh token makes any earlier timer message stale.
  defp arm(state) do
    token = make_ref()
    Clock.send_at(state.clock, self(), {:tick_deadline, token}, state.deadline)
    %{state | timer_token: token}
  end

  defp retry_deadline(state), do: Clock.monotonic_ms(state.clock) + state.interval_ms

  ## Delivery

  defp deliver(state, tick) do
    Enum.reduce(state.systems, state, fn {id, system}, state ->
      if subscribed?(system) and rem(tick.number, system.divisor) == 0 do
        case skip_reason(state, system) do
          nil -> start_dispatch(state, system, tick)
          reason -> skip(state, id, tick.number, reason)
        end
      else
        state
      end
    end)
  end

  # Reserved and draining systems are not subscribed and get no outcome.
  defp subscribed?(%{draining: true}), do: false
  defp subscribed?(%{phase: :installing}), do: false
  defp subscribed?(_system), do: true

  defp skip_reason(_state, %{phase: {:dispatching, _}}), do: :busy
  defp skip_reason(_state, %{phase: {:cleaning, _}}), do: :cleanup_pending
  defp skip_reason(_state, %{phase: {:retry, _}}), do: :cleanup_pending
  defp skip_reason(%{bus: :reconciling}, %{origin: :runtime}), do: :reconciling
  defp skip_reason(_state, %{phase: :idle}), do: nil

  defp skip(state, id, number, reason) do
    :telemetry.execute(@skipped_event, %{count: 1}, %{
      shard: @shard,
      tick_number: number,
      system_id: id,
      reason: reason
    })

    state
  end

  defp start_dispatch(state, system, tick) do
    id = system.id
    attrs = SystemSubscription.event(id, tick)
    timeout = state.dispatch_timeout_ms

    case start_task(fn -> SystemSubscription.dispatch(id, attrs, timeout) end) do
      {:ok, ref} ->
        work = %{
          ref: ref,
          result: nil,
          tick_number: tick.number,
          scheduled_at_ms: tick.scheduled_at_ms
        }

        state
        |> put_phase(id, {:dispatching, work})
        |> track(ref, id)

      :error ->
        skip(state, id, tick.number, :dispatch_unavailable)
    end
  end

  defp start_cleanup(state, id, work) do
    case start_task(fn -> SystemSubscription.teardown(id) end) do
      {:ok, ref} ->
        state
        |> put_phase(id, {:cleaning, %{work | ref: ref, result: nil}})
        |> track(ref, id)

      :error ->
        schedule_cleanup_retry(state, id, work)
    end
  end

  # The dispatch supervisor may be absent while it restarts.
  defp start_task(fun) do
    %Task{ref: ref} = Task.Supervisor.async_nolink(DispatchSupervisor, fun)
    {:ok, ref}
  catch
    :exit, _reason -> :error
  end

  defp schedule_cleanup_retry(state, id, work) do
    token = make_ref()
    Clock.send_at(state.clock, self(), {:cleanup_retry, id, token}, retry_deadline(state))
    put_phase(state, id, {:retry, Map.merge(work, %{ref: nil, result: nil, token: token})})
  end

  # Both the task's result (if any) and its :DOWN are consumed here.
  defp task_down(state, id, {:dispatching, work}, reason) do
    case work.result do
      {:ok, :ok} ->
        complete(state, id, work, nil)

      {:ok, {:error, failure}} ->
        complete(state, id, work, failure)

      {:ok, {:error, failure, {:teardown_failed, _why}}} ->
        schedule_cleanup_retry(state, id, Map.put(work, :failure, failure))

      _no_result ->
        start_cleanup(state, id, Map.put(work, :failure, {:dispatch_down, reason}))
    end
  end

  defp task_down(state, id, {:cleaning, work}, _reason) do
    case work.result do
      {:ok, :ok} -> complete(state, id, work, work.failure)
      _failed -> schedule_cleanup_retry(state, id, work)
    end
  end

  defp complete(state, id, work, failure) do
    if state.systems[id].draining,
      # A drained tombstone is dropped silently: its tick reports nothing.
      do: delete_system(state, id),
      else: finish(state, id, work, failure)
  end

  # The system is idle again before its completion lag is emitted.
  defp finish(state, id, work, failure) do
    meta = %{shard: @shard, tick_number: work.tick_number, system_id: id}
    state = put_phase(state, id, :idle)

    state =
      if failure do
        Logger.warning(
          "tick scheduler: system #{inspect(id)} failed tick #{work.tick_number}: " <>
            inspect(failure)
        )

        :telemetry.execute(@failed_event, %{count: 1}, Map.put(meta, :reason, failure))
        recover(state, state.systems[id], failure)
      else
        state
      end

    lag = max(0, Clock.monotonic_ms(state.clock) - work.scheduled_at_ms)
    :telemetry.execute(@lag_event, %{lag_ms: lag}, meta)
    state
  end

  # A runtime system whose dispatch found no handler gets its subscription
  # back; plugin subscriptions are restored by the bus itself.
  defp recover(state, %{origin: :runtime}, :no_subscriber), do: reconcile_bus(state)
  defp recover(state, _system, _failure), do: state

  defp bump(state), do: %{state | generation: state.generation + 1}

  # activate/cancel presented a token that no longer matches the id's
  # reservation. If the id has a live owner, the caller's install may have
  # overwritten the owner's subscription, so reconcile it; otherwise the
  # caller removes what it installed.
  defp stale_reservation(state, id, {caller, _tag}) do
    case state.systems do
      %{^id => %{draining: false}} ->
        {:reply, {:error, :stale_reservation, :owned}, reconcile_bus(state)}

      _ ->
        # Hold the id while the caller removes what it installed.
        {lease, state} = grant_lease(state, id, caller)
        {:reply, {:error, :stale_reservation, {:unowned, lease}}, state}
    end
  end

  defp grant_lease(state, id, caller) do
    lease = make_ref()
    mref = Process.monitor(caller)
    {lease, %{state | leases: Map.put(state.leases, mref, {id, lease})}}
  end

  defp put_system(state, system), do: put_in(state.systems[system.id], system)

  defp replace_plugin_systems(state, registrations) do
    wanted =
      Map.new(registrations, fn registration ->
        system = SystemSubscription.plugin_system(registration)
        {system.id, system}
      end)

    # Plugin systems no longer declared go away, after any work in flight.
    systems =
      Enum.reduce(state.systems, state.systems, fn
        {id, %{origin: :plugin} = system}, acc when not is_map_key(wanted, id) ->
          if system.phase == :idle,
            do: Map.delete(acc, id),
            else: Map.put(acc, id, %{system | draining: true})

        _other, acc ->
          acc
      end)

    systems = Enum.reduce(wanted, systems, &put_plugin_system/2)
    %{state | systems: systems}
  end

  defp put_plugin_system({id, declared}, systems) do
    case systems do
      %{^id => %{origin: :plugin} = system} ->
        Map.put(systems, id, %{Map.merge(system, declared) | draining: false})

      %{^id => _runtime} ->
        Logger.warning(
          "tick scheduler: plugin system #{inspect(id)} skipped, a runtime system has that id"
        )

        systems

      _ ->
        system =
          Map.merge(declared, %{origin: :plugin, phase: :idle, draining: false, reservation: nil})

        Map.put(systems, id, system)
    end
  end

  defp put_phase(state, id, phase), do: put_in(state.systems[id].phase, phase)

  defp delete_system(state, id), do: %{state | systems: Map.delete(state.systems, id)}

  defp drop_reservation(state, id) do
    case Enum.find(state.reservations, fn {_mref, rid} -> rid == id end) do
      {mref, _id} ->
        Process.demonitor(mref, [:flush])
        %{state | reservations: Map.delete(state.reservations, mref)}

      nil ->
        state
    end
  end

  defp track(state, ref, id), do: %{state | refs: Map.put(state.refs, ref, id)}

  ## Bus subscriptions

  defp watch_bus(state) do
    case Process.whereis(Subscriptions) do
      nil -> arm_bus_retry(%{state | bus: :reconciling})
      pid -> monitor_bus(state, pid)
    end
  end

  defp monitor_bus(%{bus_pid: pid} = state, pid), do: state

  defp monitor_bus(state, pid) do
    if state.bus_monitor, do: Process.demonitor(state.bus_monitor, [:flush])
    %{state | bus_pid: pid, bus_monitor: Process.monitor(pid)}
  end

  # Requests a reconciliation of this scheduler's runtime subscriptions.
  # Runtime systems skip as :reconciling until it succeeds. A pending retry
  # timer already holds the slot; a running task is asked to run again.
  defp reconcile_bus(state) do
    state = %{state | bus: :reconciling}

    case state.bus_retry do
      nil -> start_reconcile(state)
      {:timer, _token} -> state
      {:task, _ref, _generation} -> %{state | reconcile_again: true}
    end
  end

  defp start_reconcile(state) do
    namespace = state.namespace

    systems =
      for {_id, %{origin: :runtime, draining: false} = system} <- state.systems, do: system

    case start_task(fn -> SystemSubscription.reconcile(namespace, systems) end) do
      {:ok, ref} ->
        %{
          state
          | bus: :reconciling,
            bus_retry: {:task, ref, state.generation},
            reconcile_again: false
        }

      :error ->
        arm_bus_retry(%{state | bus: :reconciling})
    end
  end

  # A result is only trusted if membership has not changed since the task
  # took its snapshot; otherwise it may have installed a superseded spec (or
  # removed a newer one), so reconcile again from the current membership.
  defp reconciled(state, {:ok, pid}, generation) do
    state = monitor_bus(state, pid)

    if state.reconcile_again or generation != state.generation,
      do: start_reconcile(state),
      else: %{state | bus: :ready}
  end

  defp reconciled(state, _error, _generation), do: arm_bus_retry(state)

  defp arm_bus_retry(%{bus_retry: nil} = state) do
    token = make_ref()
    Clock.send_at(state.clock, self(), {:bus_retry, token}, retry_deadline(state))
    %{state | bus_retry: {:timer, token}}
  end

  defp arm_bus_retry(state), do: state

  ## Validation

  defp positive(_key, value) when is_integer(value) and value > 0, do: {:ok, value}
  defp positive(key, value), do: {:error, {:invalid_option, key, value}}

  defp validate_clock({module, _state} = clock) when is_atom(module) and not is_nil(module) do
    if Code.ensure_loaded?(module) and function_exported?(module, :monotonic_ms, 1) and
         function_exported?(module, :send_at, 4),
       do: {:ok, clock},
       else: {:error, {:invalid_option, :clock, clock}}
  end

  defp validate_clock(clock), do: {:error, {:invalid_option, :clock, clock}}

  defp validate_spec(%{id: id, module: module} = spec) when not is_nil(id) do
    divisor = Map.get(spec, :divisor, 1)

    cond do
      not handler?(module) ->
        {:error, {:invalid_system, :module, module}}

      not (is_integer(divisor) and divisor > 0) ->
        {:error, {:invalid_system, :divisor, divisor}}

      true ->
        {:ok,
         %{
           id: id,
           module: module,
           divisor: divisor,
           config: Map.get(spec, :config),
           origin: :runtime,
           phase: :idle,
           draining: false,
           reservation: nil
         }}
    end
  end

  defp validate_spec(spec), do: {:error, {:invalid_system, :spec, spec}}

  defp handler?(module) when is_atom(module) and not is_nil(module),
    do: Code.ensure_loaded?(module) and function_exported?(module, :handle_event, 2)

  defp handler?(_module), do: false

  defp ensure_new(state, id) do
    case state.systems do
      %{^id => %{draining: true}} ->
        {:error, {:draining, id}}

      %{^id => _system} ->
        {:error, {:already_subscribed, id}}

      _ ->
        if Enum.any?(state.leases, &match?({_mref, {^id, _lease}}, &1)),
          do: {:error, {:draining, id}},
          else: :ok
    end
  end
end
