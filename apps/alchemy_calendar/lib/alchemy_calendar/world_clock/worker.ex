defmodule AlchemyCalendar.WorldClock.Worker do
  @moduledoc """
  The clock process of one world.

  It caches the last committed clock row, that row's calendar revision and
  the monotonic baseline taken when the row was committed, and serializes
  every command for its world. Postgres stays the durable truth: each
  change locks the row, folds the time elapsed since the baseline at the
  row's current rate and pause state, applies the change, and commits. The
  cache and baseline are replaced only after the commit succeeds.

  On start it restores its row: UTC time elapsed since the row's anchor is
  folded once (none while paused, none for a backward jump), the row is
  re-anchored to the observed UTC, and unusual UTC jumps are reported.
  """

  use GenServer, restart: :temporary

  require Logger

  alias AlchemyCalendar.WorldClock.Calculation
  alias AlchemyCalendar.WorldClock.State
  alias AlchemyCalendar.WorldClock.View

  @utc_jump_event [:alchemy_calendar, :world_clock, :utc_jump]

  @doc false
  def start_link({config, world_id, init}) do
    GenServer.start_link(__MODULE__, {config, world_id, init},
      name: {:via, Registry, {config.registry, world_id}}
    )
  end

  @doc """
  Runs `fun` in one storage transaction.

  `fun` returns `{:ok, value}` to commit, after the `:before_commit` hook,
  or `{:error, reason}` to roll back. Storage exceptions are returned as
  `{:error, {:storage, exception}}`.
  """
  @spec transact(map(), (-> {:ok, term()} | {:error, term()})) :: {:ok, term()} | {:error, term()}
  def transact(config, fun) do
    storage = config.storage

    storage.transaction(fn ->
      case fun.() do
        {:ok, value} ->
          config.before_commit.()
          value

        {:error, reason} ->
          storage.rollback(reason)
      end
    end)
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, {:storage, error}}
  end

  @doc "Reads the clock row of `world_id` without a lock."
  @spec load(map(), String.t()) :: {:ok, State.t() | nil} | {:error, {:storage, term()}}
  def load(config, world_id) do
    {:ok, config.storage.get(world_id)}
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, {:storage, error}}
  end

  @impl true
  def init({config, world_id, {:started, state, definition, baseline}}) do
    {:ok, ready(config, world_id, state, definition, baseline)}
  end

  def init({config, world_id, :restore}) do
    case restore(config, world_id) do
      {:ok, data} -> {:ok, data}
      # Tagged so callers queued on this pid can tell a failed restore from a crash.
      {:error, reason} -> {:stop, {:restore_failed, reason}}
    end
  end

  @impl true
  def handle_call(:now, _from, data) do
    elapsed_ms = max(data.config.monotonic_now.() - data.baseline, 0)
    {:reply, View.build(data.state, data.definition, elapsed_ms), data}
  end

  def handle_call(:checkpoint, _from, data) do
    case change(data, :checkpoint) do
      {:ok, _view, data} -> {:reply, :ok, data}
      {:error, reason} -> {:reply, {:error, reason}, data}
    end
  end

  def handle_call({:change, operation}, _from, data) do
    case change(data, operation) do
      {:ok, view, data} -> {:reply, {:ok, view}, data}
      {:error, reason} -> {:reply, {:error, reason}, data}
    end
  end

  @impl true
  def handle_info(:checkpoint, data) do
    data =
      case change(data, :checkpoint) do
        {:ok, _view, data} ->
          data

        {:error, reason} ->
          Logger.warning(
            "world clock #{inspect(data.world_id)} checkpoint failed: #{inspect(reason)}"
          )

          data
      end

    schedule_checkpoint(data.config)
    {:noreply, data}
  end

  defp restore(config, world_id) do
    monotonic = config.monotonic_now.()
    utc = config.utc_now.()
    threshold = config.large_forward_utc_seconds

    result =
      transact(config, fn ->
        stage(
          config,
          world_id,
          utc,
          &Calculation.offline_elapsed(&1.anchor_utc, utc, threshold),
          fn folded ->
            with {:ok, definition} <-
                   revision_definition(config.storage, world_id, folded.revision) do
              {:ok, %{}, definition}
            end
          end
        )
      end)

    with {:ok, {state, definition, _view, report}} <- result do
      report_utc_jump(world_id, report)
      {:ok, ready(config, world_id, state, definition, monotonic)}
    end
  end

  defp change(data, operation) do
    monotonic = data.config.monotonic_now.()
    utc = data.config.utc_now.()
    elapsed_ms = max(monotonic - data.baseline, 0)

    result =
      transact(data.config, fn ->
        stage(
          data.config,
          data.world_id,
          utc,
          fn _row -> {elapsed_ms, nil} end,
          &apply_operation(operation, &1, data)
        )
      end)

    with {:ok, {state, definition, view, _report}} <- result do
      {:ok, view, %{data | state: state, definition: definition, baseline: monotonic}}
    end
  end

  # Locks the row, folds elapsed time under its current rate and pause
  # state, applies the change, re-anchors to `utc` and writes the row.
  defp stage(config, world_id, utc, elapsed, apply_change) do
    with {:ok, row} <- locked_row(config.storage, world_id),
         {elapsed_ms, report} = elapsed.(row),
         {:ok, folded} <- Calculation.fold(row, elapsed_ms),
         {:ok, attrs, definition} <- apply_change.(folded),
         {:ok, state} <- write(config.storage, row, folded, utc, attrs),
         {:ok, view} <- View.build(state, definition) do
      {:ok, {state, definition, view, report}}
    end
  end

  defp apply_operation(:checkpoint, _folded, data), do: {:ok, %{}, data.definition}

  defp apply_operation({:set_time, instant}, _folded, data) do
    {:ok, %{instant_minutes: instant, remainder_numerator: 0, remainder_denominator: 1},
     data.definition}
  end

  defp apply_operation(:pause, %{paused: true}, _data), do: {:error, :already_paused}
  defp apply_operation(:pause, _folded, data), do: {:ok, %{paused: true}, data.definition}
  defp apply_operation(:resume, %{paused: false}, _data), do: {:error, :not_paused}
  defp apply_operation(:resume, _folded, data), do: {:ok, %{paused: false}, data.definition}

  defp apply_operation({:set_rate, {numerator, denominator}}, _folded, data) do
    {:ok, %{rate_numerator: numerator, rate_denominator: denominator}, data.definition}
  end

  defp apply_operation({:rebase, revision}, _folded, data) do
    storage = data.config.storage

    with {:ok, definition} <- revision_definition(storage, data.world_id, revision),
         {:ok, definition} <- storage.mark_used(definition) do
      {:ok, %{revision: revision}, definition}
    else
      {:error, :not_found} -> {:error, :unknown_revision}
      {:error, reason} -> {:error, reason}
    end
  end

  defp locked_row(storage, world_id) do
    case storage.lock_clock(world_id) do
      nil -> {:error, :unknown_world}
      row -> {:ok, row}
    end
  end

  defp revision_definition(storage, world_id, revision) do
    case storage.lock_revision(world_id, revision) do
      nil -> {:error, :unknown_revision}
      definition -> {:ok, definition}
    end
  end

  defp write(storage, row, folded, utc, attrs) do
    changes =
      Map.merge(
        %{
          instant_minutes: folded.instant_minutes,
          remainder_numerator: folded.remainder_numerator,
          remainder_denominator: folded.remainder_denominator,
          anchor_utc: utc
        },
        attrs
      )

    changeset = State.changeset(row, changes)

    if changeset.valid? do
      storage.update(changeset)
    else
      {:error, changeset}
    end
  end

  defp ready(config, world_id, state, definition, baseline) do
    schedule_checkpoint(config)

    %{
      config: config,
      world_id: world_id,
      state: state,
      definition: definition,
      baseline: baseline
    }
  end

  defp schedule_checkpoint(%{checkpoint_interval_ms: :infinity}), do: :ok

  defp schedule_checkpoint(%{checkpoint_interval_ms: interval}) do
    Process.send_after(self(), :checkpoint, interval)
    :ok
  end

  defp report_utc_jump(_world_id, nil), do: :ok

  defp report_utc_jump(world_id, report) do
    metadata = %{
      world_id: world_id,
      direction: report.direction,
      delta_seconds: report.delta_seconds,
      threshold_seconds: report.threshold_seconds
    }

    :telemetry.execute(@utc_jump_event, %{delta_ms: report.delta_ms}, metadata)

    Logger.warning(
      "world clock #{inspect(world_id)} restored after a #{report.direction} UTC jump of " <>
        "#{report.delta_seconds}s (report threshold #{report.threshold_seconds}s); " <>
        if(report.direction == :backward,
          do: "no offline time was applied",
          else: "the full offline time was applied unless paused"
        ),
      world_id: world_id
    )
  end
end
