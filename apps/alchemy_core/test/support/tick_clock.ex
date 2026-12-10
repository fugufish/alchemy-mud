defmodule AlchemyCore.TestTickClock do
  @moduledoc """
  A virtual monotonic clock for scheduler tests, passed as
  `clock: {AlchemyCore.TestTickClock, pid}`.

  It implements the scheduler clock callbacks: `monotonic_ms/1` returns the
  virtual time and `send_at/4` records a timer that `advance/2` releases once
  its absolute deadline is due. Nothing sleeps. A separate fake wall-clock
  value can jump with `jump_wall/2`; the scheduler must never read it.
  """

  use GenServer

  @default_start_ms 10_000

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts)

  def child_spec(opts) do
    %{id: {__MODULE__, make_ref()}, start: {__MODULE__, :start_link, [opts]}}
  end

  @doc "Scheduler callback: the current virtual monotonic time."
  def monotonic_ms(clock), do: GenServer.call(clock, :monotonic_ms)

  @doc """
  Scheduler callback: sends `message` to `pid` once virtual time reaches
  `deadline_ms`. A deadline already due is sent at once, like
  `Process.send_after/4` with `abs: true`.
  """
  def send_at(clock, pid, message, deadline_ms),
    do: GenServer.call(clock, {:send_at, pid, message, deadline_ms})

  @doc """
  Advances virtual time by `ms` and sends every due timer in deadline order.
  Returns the arm sequence number reached before the advance, for
  `await_armed/3`.
  """
  def advance(clock, ms) when is_integer(ms) and ms >= 0,
    do: GenServer.call(clock, {:advance, ms})

  @doc """
  Waits until `pid` arms a timer after arm sequence `after_seq` whose deadline
  is in the virtual future. Returns that deadline.
  """
  def await_armed(clock, pid, after_seq, timeout \\ 5_000),
    do: GenServer.call(clock, {:await_armed, pid, after_seq}, timeout)

  @doc "Timers still pending for `pid`, as `{deadline_ms, message}` pairs."
  def pending(clock, pid), do: GenServer.call(clock, {:pending, pid})

  def now(clock), do: monotonic_ms(clock)

  @doc "Moves the fake wall clock by `delta_ms` (negative is backwards)."
  def jump_wall(clock, delta_ms), do: GenServer.call(clock, {:jump_wall, delta_ms})

  def wall_ms(clock), do: GenServer.call(clock, :wall_ms)

  @impl true
  def init(opts) do
    now = Keyword.get(opts, :start_ms, @default_start_ms)

    {:ok, %{now: now, wall: 1_700_000_000_000, timers: [], armed: [], seq: 0, waiters: []}}
  end

  @impl true
  def handle_call(:monotonic_ms, _from, state), do: {:reply, state.now, state}

  def handle_call(:wall_ms, _from, state), do: {:reply, state.wall, state}

  def handle_call({:jump_wall, delta}, _from, state),
    do: {:reply, :ok, %{state | wall: state.wall + delta}}

  def handle_call({:send_at, pid, message, deadline}, _from, state) do
    ref = make_ref()
    seq = state.seq + 1
    state = %{state | seq: seq, armed: [{seq, pid, deadline} | state.armed]}

    state =
      if deadline <= state.now do
        send(pid, message)
        state
      else
        %{state | timers: [{deadline, seq, ref, pid, message} | state.timers]}
      end

    {:reply, ref, notify_waiters(state)}
  end

  def handle_call({:advance, ms}, _from, state) do
    now = state.now + ms
    {due, later} = Enum.split_with(state.timers, fn {deadline, _, _, _, _} -> deadline <= now end)

    due
    |> Enum.sort_by(fn {deadline, seq, _, _, _} -> {deadline, seq} end)
    |> Enum.each(fn {_, _, _, pid, message} -> send(pid, message) end)

    {:reply, state.seq, %{state | now: now, timers: later}}
  end

  def handle_call({:await_armed, pid, after_seq}, from, state) do
    case armed_deadline(state, pid, after_seq) do
      nil -> {:noreply, %{state | waiters: [{from, pid, after_seq} | state.waiters]}}
      deadline -> {:reply, deadline, state}
    end
  end

  def handle_call({:pending, pid}, _from, state) do
    pending =
      for {deadline, _seq, _ref, ^pid, message} <- Enum.sort(state.timers),
          do: {deadline, message}

    {:reply, pending, state}
  end

  defp notify_waiters(state) do
    waiters =
      Enum.reject(state.waiters, fn {from, pid, after_seq} ->
        case armed_deadline(state, pid, after_seq) do
          nil ->
            false

          deadline ->
            GenServer.reply(from, deadline)
            true
        end
      end)

    %{state | waiters: waiters}
  end

  defp armed_deadline(state, pid, after_seq) do
    Enum.find_value(state.armed, fn
      {seq, ^pid, deadline} when seq > after_seq and deadline > state.now -> deadline
      _ -> nil
    end)
  end
end

defmodule AlchemyCore.TickSchedulerHelpers do
  @moduledoc """
  Shared setup and synchronization for tick scheduler tests.

  Scheduler functions are called through `apply/3` so these helpers compile
  before the scheduler API exists; a red test then fails on the call under
  test.
  """

  import ExUnit.Assertions

  alias AlchemyCore.TestTickClock

  @scheduler AlchemyCore.TickScheduler
  @tick_events [
    [:alchemy, :tick_scheduler, :tick, :duration],
    [:alchemy, :tick_scheduler, :tick, :lag],
    [:alchemy, :tick_scheduler, :tick, :skipped],
    [:alchemy, :tick_scheduler, :system, :failed]
  ]

  def tick_events, do: @tick_events

  @doc """
  Starts a virtual clock and an isolated (unnamed by default) scheduler that
  uses it, then waits for the first cadence timer. Returns a context map.
  """
  def start_scheduler(opts \\ []) do
    interval = Keyword.get(opts, :interval_ms, 100)
    clock = ExUnit.Callbacks.start_supervised!({TestTickClock, []})
    t0 = TestTickClock.now(clock)

    scheduler_opts =
      opts
      |> Keyword.put_new(:interval_ms, interval)
      |> Keyword.put_new(:name, nil)
      |> Keyword.put(:clock, {TestTickClock, clock})

    scheduler = start_scheduler_process(scheduler_opts)
    deadline = TestTickClock.await_armed(clock, scheduler, 0)

    %{
      scheduler: scheduler,
      clock: clock,
      interval: interval,
      t0: t0,
      first_deadline: deadline,
      name: Keyword.fetch!(scheduler_opts, :name)
    }
  end

  @doc "Starts a supervised scheduler with `opts` and returns its pid."
  def start_scheduler_process(opts) do
    spec = %{
      id: {@scheduler, make_ref()},
      start: {@scheduler, :start_link, [opts]},
      restart: :temporary
    }

    case ExUnit.Callbacks.start_supervised(spec) do
      {:ok, pid} ->
        pid

      {:error, reason} ->
        flunk("tick scheduler did not start with #{inspect(opts)}: #{inspect(reason)}")
    end
  end

  def subscribe_system(%{scheduler: server}, spec), do: subscribe_system(server, spec)

  def subscribe_system(server, spec),
    do: apply(@scheduler, :subscribe_system, [spec, server])

  def unsubscribe_system(%{scheduler: server}, id), do: unsubscribe_system(server, id)

  def unsubscribe_system(server, id),
    do: apply(@scheduler, :unsubscribe_system, [id, server])

  @doc """
  Advances one interval, so the scheduler fires its next tick, and waits for
  it to arm the following cadence timer.
  """
  def tick(%{clock: clock, scheduler: scheduler, interval: interval}) do
    seq = TestTickClock.advance(clock, interval)
    TestTickClock.await_armed(clock, scheduler, seq)
  end

  @doc """
  Polls the scheduler until no reconcile task is in flight and `system_id`
  has no dispatch or cleanup task in flight, or the system is gone. Returns
  `:ok`.

  A retry timer is not in flight. `bus_retry` of `{:timer, _}` and a phase of
  `{:retry, _}` count as settled: those fire only when virtual time advances,
  and waiting on them would deadlock. The next `tick/1` fires them.

  Each read is `:sys.get_state/1`, about every 2 ms, until `timeout` real
  milliseconds. On timeout it flunks with `bus_retry`, `bus` and the system's
  phase.

  Do not call this while `system_id`'s handler is deliberately blocked on a
  barrier. The phase stays `{:dispatching, _}` until that handler returns, so
  the wait runs out `timeout` and flunks.
  """
  def await_settled(%{scheduler: scheduler}, system_id, timeout \\ 5_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    poll_settled(scheduler, system_id, deadline)
  end

  @doc "Advances `ms` at once and waits for the scheduler to re-arm."
  def advance(%{clock: clock, scheduler: scheduler}, ms) do
    seq = TestTickClock.advance(clock, ms)
    TestTickClock.await_armed(clock, scheduler, seq)
  end

  @doc """
  Waits for the completion lag measurement of `system_id`'s dispatch of tick
  `n`, emitted by the scheduler process itself. Once it arrives the system is
  idle again for later ticks.
  """
  def await_completion(%{scheduler: scheduler}, system_id, n, timeout \\ 5_000) do
    # Plan §2/§3: the scheduler emits this from its own process only after it
    # has consumed the task result and :DOWN, finished cleanup and cleared busy.
    assert_receive {:tick_telemetry, ^scheduler, [:alchemy, :tick_scheduler, :tick, :lag],
                    %{lag_ms: lag}, %{system_id: ^system_id, tick_number: ^n}},
                   timeout

    lag
  end

  @doc """
  Fires the next tick and classifies what happened to `system_id` on it,
  from events only (plan §2: each eligible tick has exactly one outcome,
  its completion lag or one skipped event):

    * `:delivered`: the handler received tick `n` and it completed.
    * `{:skipped, reason}`: the scheduler withheld the delivery.
    * `:failed`: the dispatch completed without reaching the handler, for
      example with `:no_subscriber`.

  Do not use it for a tick whose handler blocks; it waits for completion.
  """
  def tick_outcome(%{scheduler: scheduler} = ctx, system_id, n, timeout \\ 5_000) do
    tick(ctx)

    receive do
      {:tick, ^system_id, ^n, _event} ->
        await_completion(ctx, system_id, n, timeout)
        :delivered

      {:tick_telemetry, ^scheduler, [:alchemy, :tick_scheduler, :tick, :skipped], %{count: 1},
       %{system_id: ^system_id, tick_number: ^n} = metadata} ->
        {:skipped, Map.fetch!(metadata, :reason)}

      {:tick_telemetry, ^scheduler, [:alchemy, :tick_scheduler, :tick, :lag], _,
       %{system_id: ^system_id, tick_number: ^n}} ->
        # The handler's own message is sent before its dispatch completes, so
        # a delivery is already in the mailbox if there was one.
        receive do
          {:tick, ^system_id, ^n, _event} -> :delivered
        after
          0 -> :failed
        end
    after
      timeout -> flunk("tick #{n} had no outcome for #{inspect(system_id)}")
    end
  end

  @doc """
  Waits for the scheduler-wide `event` of wakeup `n` (no `system_id` in its
  metadata) and returns `{measurements, metadata}`.
  """
  def await_wakeup(scheduler, event, n, timeout \\ 5_000) do
    receive do
      {:tick_telemetry, ^scheduler, ^event, measurements, %{tick_number: ^n} = metadata}
      when not is_map_key(metadata, :system_id) ->
        {measurements, metadata}
    after
      timeout -> flunk("no #{inspect(event)} telemetry for wakeup #{n}")
    end
  end

  @doc """
  Removes every already-received `event` for `system_id` from the mailbox
  and returns their tick numbers in arrival order.
  """
  def drain_system_events(event, system_id, acc \\ []) do
    receive do
      {:tick_telemetry, _pid, ^event, _measurements, %{system_id: ^system_id} = metadata} ->
        drain_system_events(event, system_id, [Map.get(metadata, :tick_number) | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  @doc """
  Attaches a telemetry handler that forwards scheduler events to the test as
  `{:tick_telemetry, emitter_pid, event, measurements, metadata}`. The
  emitter pid tells this test's scheduler apart from the application one.
  """
  def attach_telemetry(test_pid \\ self()) do
    id = {__MODULE__, make_ref()}
    :ok = :telemetry.attach_many(id, @tick_events, &__MODULE__.forward/4, test_pid)
    ExUnit.Callbacks.on_exit(fn -> :telemetry.detach(id) end)
    id
  end

  @doc false
  def forward(event, measurements, metadata, test_pid) do
    send(test_pid, {:tick_telemetry, self(), event, measurements, metadata})
  end

  @doc "A spec for the `AlchemyCore.TestFixtures.TickSystem` fixture."
  def system_spec(id, config, opts \\ []) do
    spec = %{id: id, module: AlchemyCore.TestFixtures.TickSystem, config: config}

    case Keyword.fetch(opts, :divisor) do
      {:ok, divisor} -> Map.put(spec, :divisor, divisor)
      :error -> spec
    end
  end

  @doc "The scheduler-owned runtime bus subscription id for `id`."
  def bus_id(namespace, id), do: {:tick_scheduler, namespace, id}

  def mailbox_len(pid) do
    {:message_queue_len, len} = Process.info(pid, :message_queue_len)
    len
  end

  @doc "Every tick number the fixture reported for `tag` so far."
  def drain_ticks(tag, acc \\ []) do
    receive do
      {:tick, ^tag, n, _event} -> drain_ticks(tag, [n | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  @doc "Dispatch tasks the given scheduler started under the dispatch supervisor."
  def dispatch_tasks(scheduler) do
    supervisor = AlchemyCore.TickScheduler.DispatchSupervisor

    supervisor
    |> Task.Supervisor.children()
    |> Enum.filter(fn pid ->
      case Process.info(pid, :dictionary) do
        {:dictionary, dict} -> scheduler in Keyword.get(dict, :"$callers", [])
        nil -> false
      end
    end)
  end

  # Settled when no reconcile task is running and this system has no
  # dispatch or cleanup task in flight. A missing system is settled. Retry
  # timers (`{:timer, _}`, `{:retry, _}`) are settled on purpose.
  defp poll_settled(scheduler, system_id, deadline) do
    state = :sys.get_state(scheduler)
    phase = system_phase(state, system_id)

    cond do
      settled?(state.bus_retry, phase) ->
        :ok

      System.monotonic_time(:millisecond) >= deadline ->
        flunk(
          "scheduler did not settle for #{inspect(system_id)}: " <>
            "bus_retry=#{inspect(state.bus_retry)} bus=#{inspect(state.bus)} phase=#{inspect(phase)}"
        )

      true ->
        Process.sleep(2)
        poll_settled(scheduler, system_id, deadline)
    end
  end

  defp system_phase(state, system_id) do
    case state.systems[system_id] do
      nil -> nil
      system -> system.phase
    end
  end

  defp settled?({:task, _ref, _generation}, _phase), do: false
  defp settled?(_bus_retry, {:dispatching, _work}), do: false
  defp settled?(_bus_retry, {:cleaning, _work}), do: false
  defp settled?(_bus_retry, _phase), do: true
end
