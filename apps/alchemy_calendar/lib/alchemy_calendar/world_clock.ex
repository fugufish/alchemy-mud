defmodule AlchemyCalendar.WorldClock do
  @moduledoc """
  Durable game clocks, one per world.

  A world's clock exists only after `start_world/3` creates it for an
  existing calendar revision. Its game instant, UTC anchor, revision, rate,
  epoch year and pause state persist in `world_clocks`. A running clock
  advances by monotonic time at its rate. Game time does not advance while
  the node is down: after a restart the clock resumes from its last
  persisted instant and sub-minute remainder. It never reads core's tick
  count or game time.

  Clock processes start lazily on first use under
  `AlchemyCalendar.WorldClock.Supervisor`.

  Successful calls return `{:ok, %AlchemyCalendar.WorldClock.View{}}`.
  Errors are `{:error, :unknown_world}` for a world with no clock,
  `{:error, {:storage, reason}}` when the database cannot be read or
  written, and `{:error, reason}` for invalid input or a rejected change.
  A failed call changes nothing.
  """

  alias AlchemyCalendar.WorldClock.Calculation
  alias AlchemyCalendar.WorldClock.State
  alias AlchemyCalendar.WorldClock.Supervisor, as: ClockSupervisor
  alias AlchemyCalendar.WorldClock.View
  alias AlchemyCalendar.WorldClock.Worker

  @max_integer 2_147_483_647

  @type result :: {:ok, View.t()} | {:error, term()}

  @doc """
  Creates the clock of `world_id` at instant zero on `revision`, which must
  exist, and marks that revision used in the same transaction.

  Options: `epoch_year:` positive integer (default 1), the year that
  instant zero falls on; `rate:` `{numerator, denominator}` game minutes
  per real second (default `{1, 15}`, 4x real time). Returns
  `{:error, :already_started}`
  when the world already has a clock.
  """
  @spec start_world(String.t(), pos_integer(), keyword()) :: result()
  def start_world(world_id, revision, opts \\ []) do
    with {:ok, epoch_year, rate} <- validate_start(world_id, revision, opts),
         {:ok, config} <- config() do
      monotonic = config.monotonic_now.()
      utc = config.utc_now.()

      attrs = %{
        world_id: world_id,
        revision: revision,
        instant_minutes: 0,
        remainder_numerator: 0,
        remainder_denominator: 1,
        anchor_utc: utc,
        epoch_year: epoch_year,
        rate_numerator: elem(rate, 0),
        rate_denominator: elem(rate, 1),
        paused: false
      }

      with {:ok, {state, definition, view}} <-
             Worker.transact(config, fn -> stage_start(config.storage, attrs) end),
           {:ok, _pid} <-
             start_worker(config, world_id, {:started, state, definition, monotonic}) do
        {:ok, view}
      end
    end
  end

  @doc "The current game time of `world_id`."
  @spec now(String.t()) :: result()
  def now(world_id), do: call(world_id, :now)

  @doc """
  Sets the game instant, which may move backward. Discards any fraction
  of a minute accrued so far.
  """
  @spec set_time(String.t(), non_neg_integer()) :: result()
  def set_time(world_id, instant) do
    if Calculation.valid_instant?(instant),
      do: call(world_id, {:change, {:set_time, instant}}),
      else: {:error, :invalid_instant}
  end

  @doc "Stops game time. Returns `{:error, :already_paused}` when paused."
  @spec pause(String.t()) :: result()
  def pause(world_id), do: call(world_id, {:change, :pause})

  @doc "Restarts game time. Returns `{:error, :not_paused}` when running."
  @spec resume(String.t()) :: result()
  def resume(world_id), do: call(world_id, {:change, :resume})

  @doc """
  Sets the rate in game minutes per real second. Time already elapsed is
  kept at the old rate.
  """
  @spec set_rate(String.t(), {pos_integer(), pos_integer()}) :: result()
  def set_rate(world_id, rate) do
    if Calculation.valid_rate?(rate),
      do: call(world_id, {:change, {:set_rate, rate}}),
      else: {:error, :invalid_rate}
  end

  @doc """
  Moves the clock to another existing calendar revision of its world and
  marks it used. The game instant is unchanged; no revision is edited.
  """
  @spec rebase(String.t(), pos_integer()) :: result()
  def rebase(world_id, revision) do
    if valid_revision?(revision),
      do: call(world_id, {:change, {:rebase, revision}}),
      else: {:error, :invalid_revision}
  end

  @doc """
  Persists the running clock now, as the periodic checkpoint does.
  """
  @spec checkpoint(String.t()) :: :ok | {:error, term()}
  def checkpoint(world_id), do: call(world_id, :checkpoint)

  defp stage_start(storage, attrs) do
    changeset = State.changeset(%State{}, attrs)

    with nil <- storage.lock_clock(attrs.world_id),
         definition when not is_nil(definition) <-
           storage.lock_revision(attrs.world_id, attrs.revision),
         {:ok, definition} <- storage.mark_used(definition),
         {:ok, state} <- insert(storage, changeset),
         {:ok, view} <- View.build(state, definition) do
      {:ok, {state, definition, view}}
    else
      %State{} -> {:error, :already_started}
      nil -> {:error, :unknown_revision}
      {:error, :not_found} -> {:error, :unknown_revision}
      {:error, reason} -> {:error, reason}
    end
  end

  defp insert(storage, changeset) do
    case storage.insert(changeset) do
      {:ok, state} ->
        {:ok, state}

      {:error, changeset} ->
        if Keyword.has_key?(changeset.errors, :world_id),
          do: {:error, :already_started},
          else: {:error, changeset}
    end
  end

  defp call(world_id, message, retry? \\ true) do
    with true <- valid_world_id?(world_id) || {:error, :unknown_world},
         {:ok, config} <- config(),
         {:ok, pid} <- worker(config, world_id) do
      try do
        # No call timeout: the worker's transaction is already bounded by the
        # Repo's own timeouts, and a call that gave up first could not tell
        # whether its change committed. A dead worker still ends the call.
        GenServer.call(pid, message, :infinity)
      catch
        # The registry exposes a restoring worker before its init finishes,
        # so a concurrent caller sees a failed restore as the worker's exit.
        :exit, {{:restore_failed, reason}, _call} ->
          {:error, reason}

        :exit, {reason, _call} when retry? and reason in [:noproc, :normal, :shutdown] ->
          call(world_id, message, false)

        :exit, {{:shutdown, _}, _call} when retry? ->
          call(world_id, message, false)
      end
    end
  end

  defp worker(config, world_id) do
    case Registry.lookup(config.registry, world_id) do
      [{pid, _value}] ->
        {:ok, pid}

      [] ->
        case Worker.load(config, world_id) do
          {:ok, nil} -> {:error, :unknown_world}
          {:ok, _row} -> start_worker(config, world_id, :restore)
          {:error, reason} -> {:error, reason}
        end
    end
  end

  defp start_worker(config, world_id, init) do
    case DynamicSupervisor.start_child(
           config.dynamic_supervisor,
           {Worker, {config, world_id, init}}
         ) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:ok, pid}
      {:error, {:restore_failed, reason}} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  defp config do
    {:ok, ClockSupervisor.config()}
  rescue
    ArgumentError -> {:error, :not_running}
  end

  defp validate_start(world_id, revision, opts) do
    with {:world_id, true} <- {:world_id, valid_world_id?(world_id)},
         {:revision, true} <- {:revision, valid_revision?(revision)},
         {:opts, {:ok, opts}} <- {:opts, validate_opts(opts)},
         epoch_year = Keyword.fetch!(opts, :epoch_year),
         rate = Keyword.fetch!(opts, :rate),
         {:epoch_year, true} <- {:epoch_year, valid_epoch_year?(epoch_year)},
         {:rate, true} <- {:rate, Calculation.valid_rate?(rate)} do
      {:ok, epoch_year, rate}
    else
      {:opts, {:error, unknown}} -> {:error, {:unknown_options, unknown}}
      {field, false} -> {:error, :"invalid_#{field}"}
    end
  end

  defp validate_opts(opts) when is_list(opts) do
    if Keyword.keyword?(opts),
      do: Keyword.validate(opts, epoch_year: 1, rate: {1, 15}),
      else: {:error, opts}
  end

  defp validate_opts(opts), do: {:error, opts}

  # Same rules as calendar revision world ids: valid UTF-8 without NUL,
  # not blank, at most 255 bytes.
  defp valid_world_id?(world_id) do
    is_binary(world_id) and String.valid?(world_id) and not String.contains?(world_id, <<0>>) and
      byte_size(world_id) <= 255 and String.trim(world_id) != ""
  end

  defp valid_revision?(revision), do: is_integer(revision) and revision in 1..@max_integer
  defp valid_epoch_year?(year), do: is_integer(year) and year in 1..@max_integer
end
