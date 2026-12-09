defmodule AlchemyCalendar.WorldClock.Storage do
  @moduledoc """
  Database access for world clocks.

  Every read and write the clock makes goes through this module, so a
  replacement module passed as the supervisor's `:storage` option sees all
  of them. Functions raise when the database is unreachable; callers turn
  that into `{:error, {:storage, reason}}`.
  """

  import Ecto.Query

  alias Alchemy.Repo
  alias AlchemyCalendar.Definition
  alias AlchemyCalendar.WorldClock.State

  @doc "Runs `fun` in a transaction."
  @spec transaction((-> term())) :: {:ok, term()} | {:error, term()}
  def transaction(fun) when is_function(fun, 0), do: Repo.transaction(fun)

  @doc "Aborts the current transaction with `reason`."
  @spec rollback(term()) :: no_return()
  def rollback(reason), do: Repo.rollback(reason)

  @doc "The clock row for `world_id`, or `nil`, without a lock."
  @spec get(String.t()) :: State.t() | nil
  def get(world_id), do: Repo.one(by_world(world_id))

  @doc "The clock row for `world_id`, or `nil`, locked for update."
  @spec lock_clock(String.t()) :: State.t() | nil
  def lock_clock(world_id), do: world_id |> by_world() |> lock("FOR UPDATE") |> Repo.one()

  @doc "The hydrated calendar revision, or `nil`, locked for update."
  @spec lock_revision(String.t(), pos_integer()) :: Definition.t() | nil
  def lock_revision(world_id, revision) do
    Definition
    |> where([d], d.world_id == ^world_id and d.revision == ^revision)
    |> lock("FOR UPDATE")
    |> Repo.one()
    |> case do
      nil -> nil
      row -> Definition.hydrate(row)
    end
  end

  @doc "Marks a revision used in the caller's transaction; see `AlchemyCalendar.mark_used/1`."
  @spec mark_used(Definition.t()) :: {:ok, Definition.t()} | {:error, :not_found}
  def mark_used(%Definition{} = definition), do: AlchemyCalendar.mark_used(definition)

  @doc "Inserts a clock row."
  @spec insert(Ecto.Changeset.t()) :: {:ok, State.t()} | {:error, Ecto.Changeset.t()}
  def insert(%Ecto.Changeset{} = changeset), do: Repo.insert(changeset)

  @doc "Updates a clock row."
  @spec update(Ecto.Changeset.t()) :: {:ok, State.t()} | {:error, Ecto.Changeset.t()}
  def update(%Ecto.Changeset{} = changeset), do: Repo.update(changeset)

  defp by_world(world_id), do: where(State, [c], c.world_id == ^world_id)
end
