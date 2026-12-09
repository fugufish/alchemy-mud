defmodule AlchemyCore.Entity.Quarantine do
  @moduledoc """
  Marks durable entities whose Branch gave up so later load passes skip them,
  and clears that mark for an operator.

  Setting and clearing are atomic row updates that advance `lock_version`.
  Neither attaches nor stops a process; a cleared entity is attached by the
  next load pass. `[:alchemy, :entity, :quarantine, :set]` and
  `[:alchemy, :entity, :quarantine, :cleared]` fire after commit, only when
  the row actually changed.
  """

  require Logger

  alias AlchemyCore.Entity.Store

  @max_attempts 6
  @base_backoff_ms 100
  @max_backoff_ms 5_000

  @doc "Clears the quarantine mark on `id`. `opts` accepts `repo:`."
  @spec clear(String.t(), keyword()) :: :ok | {:error, term()}
  def clear(id, opts \\ []) do
    repo = Keyword.get(opts, :repo, Alchemy.Repo)

    case Store.clear_quarantine(repo, id) do
      {:ok, {:cleared, parent_id}} ->
        emit(:cleared, %{entity_id: id, parent_id: parent_id})

      {:ok, :unchanged} ->
        :ok

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc false
  @spec set(module(), String.t(), String.t() | nil, term()) :: :ok | {:error, term()}
  def set(repo, id, parent_id, reason) do
    case Store.set_quarantine(repo, id) do
      {:ok, {:set, _stored_parent}} ->
        emit(:set, %{entity_id: id, parent_id: parent_id, reason: reason})

      {:ok, :unchanged} ->
        :ok

      {:error, error} ->
        {:error, error}
    end
  end

  @doc """
  True when a give-up reason is a Store load failure (`{:db, _}` or a
  `Store.Error`), which marks unavailable or incompatible storage rather than
  a failing entity.
  """
  @spec store_failure?(term()) :: boolean()
  def store_failure?({:db, _}), do: true
  def store_failure?(%Store.Error{}), do: true
  def store_failure?({:start_failed, reason}), do: store_failure?(reason)
  def store_failure?({:init_failed, {_child, reason}}), do: store_failure?(reason)
  def store_failure?({:shutdown, reason}), do: store_failure?(reason)
  def store_failure?({:error, reason}), do: store_failure?(reason)
  def store_failure?(_reason), do: false

  @doc "True when a Store load failure was a DB error, which is retried automatically."
  @spec db_failure?(term()) :: boolean()
  def db_failure?({:db, _}), do: true
  def db_failure?({:start_failed, reason}), do: db_failure?(reason)
  def db_failure?({:init_failed, {_child, reason}}), do: db_failure?(reason)
  def db_failure?({:shutdown, reason}), do: db_failure?(reason)
  def db_failure?({:error, reason}), do: db_failure?(reason)
  def db_failure?(_reason), do: false

  @doc false
  # Started and linked by Contents. Persists the mark, then runs `after_attempt`
  # once whatever the outcome, then retries a failed write with bounded
  # exponential backoff. It dies with its Contents.
  @spec start_link(module(), String.t(), String.t() | nil, term(), (-> any())) :: {:ok, pid()}
  def start_link(repo, id, parent_id, reason, after_attempt) do
    pid =
      spawn_link(fn ->
        result = set(repo, id, parent_id, reason)
        after_attempt.()
        retry(result, repo, id, parent_id, reason, 1)
      end)

    {:ok, pid}
  end

  defp retry(:ok, _repo, _id, _parent_id, _reason, _attempt), do: :ok

  defp retry({:error, error}, _repo, id, _parent_id, _reason, attempt)
       when attempt >= @max_attempts do
    Logger.error(
      "entity #{id} quarantine write failed after #{attempt} attempts: #{inspect(error)}"
    )
  end

  defp retry({:error, error}, repo, id, parent_id, reason, attempt) do
    delay = min(@base_backoff_ms * Integer.pow(2, attempt - 1), @max_backoff_ms)

    Logger.warning(
      "entity #{id} quarantine write failed, retrying in #{delay}ms: #{inspect(error)}"
    )

    Process.send_after(self(), :retry, delay)

    receive do
      :retry -> :ok
    end

    retry(set(repo, id, parent_id, reason), repo, id, parent_id, reason, attempt + 1)
  end

  defp emit(transition, metadata) do
    :telemetry.execute([:alchemy, :entity, :quarantine, transition], %{count: 1}, metadata)
  end
end
