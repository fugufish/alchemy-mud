defmodule AlchemyCore.TickScheduler do
  @moduledoc """
  The game loop: a monotonic, fixed-interval tick scheduler.

  Cadence comes from an injected clock (`AlchemyCore.TickScheduler.Clock`)
  in its monotonic domain. Each wakeup handles the current deadline token
  only, increments the tick number by one, and anchors the next deadline to
  the previous intended one. A late wakeup skips every missed deadline slot
  (reported once by skipped telemetry without `system_id`). Logical
  `game_time_ms` still advances by those slots, so tick numbers stay
  contiguous while game time tracks the intended elapsed shard time.

  Scheduled systems have a positive `divisor`; a system is eligible on
  tick `n` when `rem(n, divisor) == 0`. A system has at most one delivery in
  flight and no pending tick queue. An eligible tick it cannot take is
  withheld and reported as one skipped event tagged with a reason.

  ## Options

    * `:interval_ms` - positive integer; defaults to the `:interval_ms` of
      `config :alchemy_core, AlchemyCore.TickScheduler`.
    * `:clock` - `{module, state}`; defaults to
      `{AlchemyCore.TickScheduler.Clock.System, nil}`.
    * `:name` - registered name, default `AlchemyCore.TickScheduler`;
      `nil` starts an unnamed instance.
    * `:dispatch_timeout_ms` - positive integer, default `5_000`.

  ## Telemetry

  Metadata always holds `shard: :default` and `tick_number`.

    * `[:alchemy, :tick_scheduler, :tick, :duration]` - `%{duration_ms: n}`,
      once per wakeup.
    * `[:alchemy, :tick_scheduler, :tick, :lag]` - `%{lag_ms: n}`, once per
      wakeup (`max(0, actual - intended deadline)`) and, with `system_id`,
      once per system dispatch completion.
    * `[:alchemy, :tick_scheduler, :tick, :skipped]` - `%{count: n}`, once
      per withheld eligible delivery (with `system_id` and `reason`) or once
      for missed global deadline slots (without `system_id`).
  """

  use GenServer, restart: :permanent

  alias AlchemyCore.TickScheduler.Clock

  @default_clock {AlchemyCore.TickScheduler.Clock.System, nil}
  @default_dispatch_timeout_ms 5_000
  @shard :default

  @duration_event [:alchemy, :tick_scheduler, :tick, :duration]
  @lag_event [:alchemy, :tick_scheduler, :tick, :lag]
  @skipped_event [:alchemy, :tick_scheduler, :tick, :skipped]

  @typedoc """
  A system's delivery phase. Only `:idle` may receive a tick; the others
  withhold eligible ticks with the matching skip reason:

    * `{:dispatching, info}` - a dispatch task (including a timeout cleanup
      inside it) is in flight: `:busy`.
    * `{:cleaning, info}` - a scheduler-started cleanup task is in flight:
      `:cleanup_pending`.
    * `{:retry, token}` - a cleanup retry timer is outstanding:
      `:cleanup_pending`.
  """
  @type phase :: :idle | {:dispatching, map()} | {:cleaning, map()} | {:retry, reference()}

  @type system_id :: term()

  @type system :: %{
          id: system_id(),
          module: module(),
          divisor: pos_integer(),
          config: term(),
          origin: :runtime | :plugin,
          phase: phase()
        }

  ## Public API

  def start_link(opts \\ []) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    gen_opts = if name, do: [name: name], else: []
    GenServer.start_link(__MODULE__, Keyword.put(opts, :name, name), gen_opts)
  end

  @doc """
  Subscribes a runtime system. The spec holds a unique `:id`, a handler
  `:module` implementing `Alchemy.EventHandler`, a positive `:divisor`
  (default 1) and an optional `:config`.
  """
  @spec subscribe_system(map(), GenServer.server()) :: {:ok, system_id()} | {:error, term()}
  def subscribe_system(spec, server \\ __MODULE__),
    do: GenServer.call(server, {:subscribe_system, spec})

  @doc "Removes the runtime system `id`."
  @spec unsubscribe_system(system_id(), GenServer.server()) :: :ok | {:error, :not_found}
  def unsubscribe_system(id, server \\ __MODULE__),
    do: GenServer.call(server, {:unsubscribe_system, id})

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
        systems: %{}
      }

      {:ok, arm(state)}
    else
      {:error, reason} -> {:stop, reason}
    end
  end

  @impl true
  def handle_call({:subscribe_system, spec}, _from, state) do
    with {:ok, system} <- validate_spec(spec),
         :ok <- ensure_new(state, system.id) do
      {:reply, {:ok, system.id}, put_in(state.systems[system.id], system)}
    else
      {:error, _} = error -> {:reply, error, state}
    end
  end

  def handle_call({:unsubscribe_system, id}, _from, state) do
    case state.systems do
      %{^id => %{origin: :runtime}} ->
        {:reply, :ok, %{state | systems: Map.delete(state.systems, id)}}

      _ ->
        {:reply, {:error, :not_found}, state}
    end
  end

  @impl true
  def handle_info({:tick_deadline, token}, %{timer_token: token} = state) do
    {:noreply, wakeup(state)}
  end

  def handle_info({:tick_deadline, _stale}, state), do: {:noreply, state}

  def handle_info(_message, state), do: {:noreply, state}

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

  ## Delivery

  defp deliver(state, tick) do
    Enum.reduce(state.systems, state, fn {id, system}, state ->
      if rem(tick.number, system.divisor) == 0 do
        case skip_reason(state, system) do
          nil -> start_dispatch(state, system, tick)
          reason -> skip(state, id, tick.number, reason)
        end
      else
        state
      end
    end)
  end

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

  # Delivery to an idle eligible system. A started dispatch must move the
  # system to {:dispatching, %{ref:, tick_number:, scheduled_at_ms:}} so later
  # eligible ticks skip as :busy. No dispatch path exists yet, so the
  # delivery is withheld as :dispatch_unavailable.
  defp start_dispatch(state, system, tick),
    do: skip(state, system.id, tick.number, :dispatch_unavailable)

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
           phase: :idle
         }}
    end
  end

  defp validate_spec(spec), do: {:error, {:invalid_system, :spec, spec}}

  defp handler?(module) when is_atom(module) and not is_nil(module),
    do: Code.ensure_loaded?(module) and function_exported?(module, :handle_event, 2)

  defp handler?(_module), do: false

  defp ensure_new(state, id) do
    if Map.has_key?(state.systems, id), do: {:error, {:already_subscribed, id}}, else: :ok
  end
end
