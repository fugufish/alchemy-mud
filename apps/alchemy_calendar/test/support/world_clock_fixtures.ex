defmodule WorldClockFixtures do
  @moduledoc """
  Helpers for world-clock tests.

  Modules that do not exist until the clock is implemented are resolved at
  runtime so these helpers compile before the implementation does.
  """

  import ExUnit.Callbacks, only: [start_supervised!: 1, stop_supervised!: 1, on_exit: 1]

  alias Ecto.Adapters.SQL.Sandbox

  @utc_jump_event [:alchemy_calendar, :world_clock, :utc_jump]
  @supervisor_child_id :world_clock_supervisor_under_test
  @start_utc ~U[2026-03-01 12:00:00.000000Z]
  @start_monotonic -1_000_000

  def world_clock, do: Module.concat(["AlchemyCalendar", "WorldClock"])
  def supervisor, do: Module.concat(["AlchemyCalendar", "WorldClock", "Supervisor"])
  def view_module, do: Module.concat(["AlchemyCalendar", "WorldClock", "View"])
  def utc_jump_event, do: @utc_jump_event
  def start_utc, do: @start_utc

  @doc "Calls `AlchemyCalendar.WorldClock.<fun>` resolved at runtime."
  def clock(fun, args), do: apply(world_clock(), fun, args)

  @doc "Calls `AlchemyCalendar.<fun>` resolved at runtime."
  def calendar(fun, args), do: apply(Module.concat(["AlchemyCalendar"]), fun, args)

  @doc "Checks out the sandbox in shared mode so clock workers can reach it."
  def checkout_shared! do
    :ok = Sandbox.checkout(Alchemy.Repo)
    Sandbox.mode(Alchemy.Repo, {:shared, self()})
    :ok
  end

  @doc """
  Starts an independent fake monotonic clock (integer milliseconds) and UTC
  clock owned by the test supervisor.
  """
  def fake_clock do
    agent =
      start_supervised!(
        Supervisor.child_spec(
          {Agent, fn -> %{monotonic: @start_monotonic, utc: @start_utc} end},
          id: {:fake_clock, make_ref()}
        )
      )

    %{
      agent: agent,
      monotonic_now: fn -> Agent.get(agent, & &1.monotonic) end,
      utc_now: fn -> Agent.get(agent, & &1.utc) end
    }
  end

  def advance_monotonic(%{agent: agent}, ms) when is_integer(ms) and ms >= 0 do
    Agent.update(agent, &%{&1 | monotonic: &1.monotonic + ms})
  end

  def advance_utc(%{agent: agent}, ms) when is_integer(ms) do
    Agent.update(agent, &%{&1 | utc: DateTime.add(&1.utc, ms, :millisecond)})
  end

  def utc(%{agent: agent}), do: Agent.get(agent, & &1.utc)

  @doc """
  Starts `AlchemyCalendar.WorldClock.Supervisor` under the test supervisor
  with the fake clocks and no armed checkpoint timer.
  """
  def start_clocks!(clock, extra \\ []) do
    opts =
      [
        monotonic_now: clock.monotonic_now,
        utc_now: clock.utc_now,
        checkpoint_interval_ms: :infinity
      ]
      |> Keyword.merge(extra)

    start_supervised!(Supervisor.child_spec({supervisor(), opts}, id: @supervisor_child_id))
  end

  @doc "Stops the clock supervisor and its workers, as on a server shutdown."
  def stop_clocks! do
    stop_supervised!(@supervisor_child_id)
  end

  def restart_clocks!(clock, extra \\ []) do
    stop_clocks!()
    start_clocks!(clock, extra)
  end

  def create_revision!(world_id, overrides \\ %{}) do
    attrs = Map.merge(CalendarFixtures.valid_attrs(), Map.new(overrides))
    {:ok, definition} = calendar(:create_revision, [world_id, attrs])
    definition
  end

  def get_revision(world_id, revision), do: calendar(:get_revision, [world_id, revision])

  @doc "The Moment T46 conversion gives for `instant`, with the epoch year shift."
  def expected_moment(world_id, revision, instant, epoch_year) do
    definition = get_revision(world_id, revision)

    {:ok, moment} =
      apply(Module.concat(["AlchemyCalendar", "Conversion"]), :convert, [definition, instant])

    %{moment | year: moment.year + epoch_year - 1}
  end

  @doc "The persisted `world_clocks` row for `world_id`, or `nil`."
  def clock_row(world_id) do
    %{columns: columns, rows: rows} =
      Alchemy.Repo.query!(
        """
        SELECT world_id, instant_minutes, remainder_numerator, remainder_denominator,
               anchor_utc, revision, epoch_year, rate_numerator, rate_denominator,
               paused, inserted_at, updated_at
        FROM world_clocks WHERE world_id = $1
        """,
        [world_id]
      )

    case rows do
      [] ->
        nil

      [row] ->
        columns
        |> Enum.map(&String.to_atom/1)
        |> Enum.zip(row)
        |> Map.new()
        |> Map.update!(:anchor_utc, &to_utc/1)
    end
  end

  def clock_count do
    %{rows: [[count]]} = Alchemy.Repo.query!("SELECT count(*) FROM world_clocks", [])
    count
  end

  def revision_rows do
    Alchemy.Repo.query!(
      "SELECT world_id, revision, used_at, updated_at FROM calendar_revisions ORDER BY id",
      []
    ).rows
  end

  def same_instant?(%DateTime{} = left, %DateTime{} = right),
    do: DateTime.compare(left, right) == :eq

  defp to_utc(%DateTime{} = value), do: value
  defp to_utc(%NaiveDateTime{} = value), do: DateTime.from_naive!(value, "Etc/UTC")

  @doc "Asserts `result` is a successful view and returns the view."
  def view!({:ok, view}) do
    unless is_map(view) and Map.get(view, :__struct__) == view_module() do
      raise ExUnit.AssertionError,
        message: "expected an #{inspect(view_module())} struct, got: #{inspect(view)}"
    end

    unless match?(%AlchemyCalendar.Moment{}, view.moment) do
      raise ExUnit.AssertionError, message: "expected a Moment, got: #{inspect(view.moment)}"
    end

    view
  end

  def view!(other) do
    raise ExUnit.AssertionError, message: "expected {:ok, view}, got: #{inspect(other)}"
  end

  def now!(world_id), do: view!(clock(:now, [world_id]))

  @doc "Runs the explicit checkpoint and asserts it succeeded."
  def checkpoint!(world_id) do
    case clock(:checkpoint, [world_id]) do
      :ok -> :ok
      {:ok, _} -> :ok
      other -> raise ExUnit.AssertionError, message: "checkpoint failed: #{inspect(other)}"
    end
  end

  @doc "Forwards UTC-jump telemetry to `pid` for the rest of the test."
  def attach_utc_jump(pid \\ self()) do
    id = {__MODULE__, make_ref()}
    :ok = :telemetry.attach(id, @utc_jump_event, &__MODULE__.handle_telemetry/4, pid)
    on_exit(fn -> :telemetry.detach(id) end)
    :ok
  end

  def handle_telemetry(event, measurements, metadata, pid) do
    send(pid, {:utc_jump, event, measurements, metadata})
  end

  @doc "Restarts core's tick scheduler, which resets its tick count."
  def restart_tick_scheduler! do
    before = Process.whereis(AlchemyCore.TickScheduler)
    :ok = Supervisor.terminate_child(AlchemyCore.Supervisor, AlchemyCore.TickScheduler)
    {:ok, pid} = Supervisor.restart_child(AlchemyCore.Supervisor, AlchemyCore.TickScheduler)
    {before, pid}
  end

  @doc """
  A transaction hook for `:before_commit` that rolls back only while armed.
  """
  def before_commit_hook do
    fn ->
      if :persistent_term.get({__MODULE__, :rollback}, false) do
        Alchemy.Repo.rollback(:injected_commit_failure)
      end

      :ok
    end
  end

  def arm_rollback!(armed?) do
    :persistent_term.put({__MODULE__, :rollback}, armed?)
    on_exit(fn -> :persistent_term.erase({__MODULE__, :rollback}) end)
  end
end

defmodule WorldClockFixtures.FailingStorage do
  @moduledoc """
  A `:storage` module that forwards every call to
  `AlchemyCalendar.WorldClock.Storage` and, while failing, raises the error
  an unreachable database raises instead.
  """

  @key {__MODULE__, :failing}

  def fail!(failing?) do
    :persistent_term.put(@key, failing?)
    ExUnit.Callbacks.on_exit(fn -> :persistent_term.erase(@key) end)
  end

  def unquote(:"$handle_undefined_function")(fun, args) do
    if :persistent_term.get(@key, false) do
      raise DBConnection.ConnectionError,
            "injected storage failure in #{fun}/#{length(args)}"
    else
      apply(Module.concat(["AlchemyCalendar", "WorldClock", "Storage"]), fun, args)
    end
  end
end
