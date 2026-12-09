defmodule AlchemyCore.ActionAudit do
  @moduledoc """
  One durable audit row for a resolved action, keyed by its idempotency key.

  A row is written before its change requests are dispatched. It records the
  versions, RNG, trace, outcome, resolution, and replay input needed to audit
  and replay the action.

  Row states:

    * fresh: `status: "unapplied"` with `dispatch_attempts: 0`
    * applied: `status: "applied"`, meaning the entity handler acknowledged the
      dispatch in memory (not a durable flush)
    * needs reconciliation: `status: "unapplied"` with `dispatch_attempts > 0`

  Every helper takes the repo as its first argument. Binary term columns are
  written with `encode_term/1` and read with `decode_term/1`, which decodes with
  `[:safe]`. `json_safe/1` turns a term into the deterministic JSON-safe shape
  stored in the `trace` and `outcome` columns.
  """

  use Ecto.Schema

  import Ecto.Query

  @primary_key {:id, :binary_id, autogenerate: true}

  schema "action_audits" do
    field(:idempotency_key, :string)
    field(:action_id, :binary_id)
    field(:actor_id, :string)
    field(:apply_to_id, :string)
    field(:ruleset_id, :string)
    field(:ruleset_version, :integer)
    field(:content_version, :integer)
    field(:action_kind, :string)
    field(:action_kind_version, :integer)
    field(:rng_algorithm, :string)
    field(:rng_version, :integer)
    field(:seed, :binary)
    field(:trace, :map)
    field(:outcome, :map)
    field(:resolution, :binary)
    field(:replay_input, :binary)
    field(:status, :string, default: "unapplied")
    field(:dispatch_attempts, :integer, default: 0)
    field(:dispatched_at, :utc_datetime_usec)
    field(:last_error, :string)
    field(:applied_at, :utc_datetime_usec)

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @insertable [
    :idempotency_key,
    :action_id,
    :actor_id,
    :apply_to_id,
    :ruleset_id,
    :ruleset_version,
    :content_version,
    :action_kind,
    :action_kind_version,
    :rng_algorithm,
    :rng_version,
    :seed,
    :trace,
    :outcome,
    :resolution,
    :replay_input
  ]

  @doc """
  Inserts a fresh row inside `repo.transaction/1`.

  Returns `{:ok, :conflict}` when a row with the same `idempotency_key` already
  exists. Database and connection failures (`Postgrex.Error`,
  `DBConnection.ConnectionError`, `DBConnection.TransactionError`) are rescued
  and returned as `{:error, exception}`; other exceptions raise.
  """
  @spec insert(module(), map() | keyword()) :: {:ok, t()} | {:ok, :conflict} | {:error, term()}
  def insert(repo, attrs) do
    now = DateTime.utc_now()

    row =
      attrs
      |> Map.new()
      |> Map.take(@insertable)
      |> Map.merge(%{id: Ecto.UUID.generate(), inserted_at: now, updated_at: now})

    repo.transaction(fn ->
      case repo.insert_all(__MODULE__, [row],
             on_conflict: :nothing,
             conflict_target: :idempotency_key,
             returning: true
           ) do
        {1, [record]} -> record
        {0, _} -> :conflict
      end
    end)
  rescue
    exception in [Postgrex.Error, DBConnection.ConnectionError, DBConnection.TransactionError] ->
      {:error, exception}
  end

  @doc "Returns the row for `key`, or `nil`."
  @spec get_by_key(module(), String.t()) :: t() | nil
  def get_by_key(repo, key), do: repo.get_by(__MODULE__, idempotency_key: key)

  @doc """
  Locks the row for `key` `FOR UPDATE` and claims it for its single dispatch.

  A fresh row gets `dispatch_attempts: 1` and `dispatched_at` and is returned as
  `{:ok, :claimed, record}`. An applied row returns `{:ok, :already_applied,
  record}` and an unapplied row with a recorded attempt returns
  `{:ok, :needs_reconciliation, record}`; neither is written. A missing row
  returns `{:error, :not_found}`. Database and connection failures are returned
  as `{:error, exception}`; other exceptions raise.
  """
  @spec claim_for_dispatch(module(), String.t()) ::
          {:ok, :claimed | :already_applied | :needs_reconciliation, t()} | {:error, term()}
  def claim_for_dispatch(repo, key) do
    result =
      repo.transaction(fn ->
        query =
          from(audit in __MODULE__, where: audit.idempotency_key == ^key, lock: "FOR UPDATE")

        case repo.one(query) do
          nil ->
            repo.rollback(:not_found)

          %__MODULE__{status: "applied"} = record ->
            {:already_applied, record}

          %__MODULE__{dispatch_attempts: attempts} = record when attempts > 0 ->
            {:needs_reconciliation, record}

          record ->
            now = DateTime.utc_now()

            claimed =
              record
              |> Ecto.Changeset.change(dispatch_attempts: 1, dispatched_at: now, updated_at: now)
              |> repo.update!()

            {:claimed, claimed}
        end
      end)

    case result do
      {:ok, {state, record}} -> {:ok, state, record}
      {:error, reason} -> {:error, reason}
    end
  rescue
    exception in [Postgrex.Error, DBConnection.ConnectionError, DBConnection.TransactionError] ->
      {:error, exception}
  end

  @doc """
  Marks `record` applied, only if its row is still `unapplied`.

  Returns `{:error, :not_unapplied}` when no unapplied row matched. Database
  and connection failures are returned as `{:error, exception}`; other
  exceptions raise.
  """
  @spec mark_applied(module(), t()) :: {:ok, t()} | {:error, term()}
  def mark_applied(repo, %__MODULE__{id: id}) do
    now = DateTime.utc_now()

    query =
      from(audit in __MODULE__,
        where: audit.id == ^id and audit.status == "unapplied",
        select: audit
      )

    case repo.update_all(query, set: [status: "applied", applied_at: now, updated_at: now]) do
      {1, [record]} -> {:ok, record}
      {0, _} -> {:error, :not_unapplied}
    end
  rescue
    exception in [Postgrex.Error, DBConnection.ConnectionError, DBConnection.TransactionError] ->
      {:error, exception}
  end

  @doc """
  Writes `reason` to `last_error`, leaving `status` and `dispatch_attempts`
  unchanged. A binary reason is stored as is; any other term is inspected.

  Returns `{:error, :not_found}` when the row is gone. Database and connection
  failures are returned as `{:error, exception}`; other exceptions raise.
  """
  @spec record_error(module(), t(), term()) :: {:ok, t()} | {:error, term()}
  def record_error(repo, %__MODULE__{id: id}, reason) do
    message = if is_binary(reason), do: reason, else: inspect(reason)
    now = DateTime.utc_now()
    query = from(audit in __MODULE__, where: audit.id == ^id, select: audit)

    case repo.update_all(query, set: [last_error: message, updated_at: now]) do
      {1, [record]} -> {:ok, record}
      {0, _} -> {:error, :not_found}
    end
  rescue
    exception in [Postgrex.Error, DBConnection.ConnectionError, DBConnection.TransactionError] ->
      {:error, exception}
  end

  @doc """
  Converts `term` into a deterministic JSON-safe value.

  Atoms other than `nil`, `true`, and `false` become strings, tuples become
  lists, structs become maps without `__struct__`, map keys become strings, and
  binaries that are not valid UTF-8 become lowercase hex. Other non-JSON terms
  such as pids and functions are inspected.
  """
  @spec json_safe(term()) :: term()
  def json_safe(term) when term in [nil, true, false], do: term
  def json_safe(term) when is_atom(term), do: Atom.to_string(term)
  def json_safe(term) when is_number(term), do: term

  def json_safe(term) when is_binary(term) do
    if String.valid?(term), do: term, else: Base.encode16(term, case: :lower)
  end

  def json_safe(term) when is_tuple(term), do: term |> Tuple.to_list() |> json_safe()
  def json_safe(term) when is_list(term), do: Enum.map(term, &json_safe/1)
  def json_safe(%_{} = struct), do: struct |> Map.from_struct() |> json_safe()

  def json_safe(term) when is_map(term) do
    Map.new(term, fn {key, value} -> {json_key(key), json_safe(value)} end)
  end

  def json_safe(term), do: inspect(term)

  defp json_key(key) do
    case json_safe(key) do
      string when is_binary(string) -> string
      other when is_integer(other) or is_float(other) -> to_string(other)
      other -> inspect(other)
    end
  end

  @doc "Encodes `term` for a binary term column."
  @spec encode_term(term()) :: binary()
  def encode_term(term), do: :erlang.term_to_binary(term, [:deterministic])

  @doc "Decodes a binary term column with `[:safe]`."
  @spec decode_term(binary()) :: term()
  def decode_term(binary) when is_binary(binary), do: :erlang.binary_to_term(binary, [:safe])
end
