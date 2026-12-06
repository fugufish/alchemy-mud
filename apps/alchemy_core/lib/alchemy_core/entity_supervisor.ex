defmodule AlchemyCore.EntitySupervisor do
  @moduledoc """
  The entity root: a `DynamicSupervisor` of one `AlchemyCore.Entity.Branch`
  per attached entity. Branches are `:temporary`, so an entity failure never
  restarts the root or any other core service.

  ```text
  AlchemyCore.Supervisor
  └─ AlchemyCore.EntitySupervisor (DynamicSupervisor, :one_for_one)
     └─ AlchemyCore.Entity.Branch (one per attached ID, temporary)
        ├─ child_specs(attach_data) children (in order)
        └─ AlchemyCore.Entity.Server (last)
  ```

  Branches register `{AlchemyCore.Entity.Branch, entity_id}` in
  `AlchemyCore.Registry`. A ready server registers
  `{AlchemyCore.Entity, entity_id}` in the same registry. Ready means its
  `init/1` returned `{:ok, state}` and it has been published after all subtree
  children started. `:restarting` also covers a first start still in progress.

  ## Attach and lifecycle

  `attach(entity_id, module, attach_data \\ nil, opts \\ [])` validates the
  required `Alchemy.Entity` callbacks before starting a branch. It returns
  `{:ok, branch_pid}` only after the first subtree is ready. Possible errors
  include:

    * `{:error, %AlchemyCore.Entity.ContractError{module: module, missing: callbacks}}`
      for an unloaded module (`missing: [], reason: :not_loaded`) or missing
      required callbacks (`missing` lists `{name, arity}` pairs).
    * `{:error, {:already_attached, entity_id}}` when that ID is attached.
    * `{:error, {:invalid_child_specs, reason}}` when the first
      `child_specs/1` result is unusable: `{:duplicate_id, id}` when child IDs
      repeat or use the reserved `AlchemyCore.Entity.Server` ID,
      `{:bad_return, value}` when it does not return a list, or
      `{kind, reason}` when it or child spec normalization raises, throws or
      exits.
    * `{:error, {:init_failed, {child_id, reason}}}` when the initial entity
      or child start fails. No part of that failed attachment remains.
    * `{:error, reason}` for other startup errors returned by the dynamic root.

  `opts` accepts `max_restarts` (default `3`) and `max_seconds` (default `5`).
  Every top-level child exit, including `:normal`, fails the whole entity;
  child spec `restart` values are ignored and `shutdown` values are honoured.
  Failures within the sliding window restart the whole subtree. Once failures
  exceed `max_restarts`, the branch gives up and the entity becomes
  `:not_found`. Each restart calls `child_specs/1` and `Alchemy.Entity.init/1`
  again with the original `attach_data`; state is not restored. An unusable
  `child_specs/1` result on a restart is a counted failure of that
  incarnation, not a branch crash.

  `status/1` returns `:running` when ready, `:restarting` while attached but
  not ready, or `:not_found`. `whereis/1` returns the ready live server pid or
  `nil`. `detach/1` returns `:ok` after the subtree is gone, or
  `{:error, :not_found}`. The initial `init/1` and child starts run while the
  root starts the branch, so a slow first initialization blocks other root
  attaches and detaches until it finishes.

  See `AlchemyCore.EventBus` for the `[:alchemy, :entity, :failed]` event and
  all its metadata. A branch crash is a core bug: the temporary branch and its
  subtree are removed without restarting the entity and without emitting the
  entity `:failed` telemetry event.
  """

  use DynamicSupervisor, restart: :permanent

  alias AlchemyCore.Entity.{Branch, ContractError}

  @registry AlchemyCore.Registry

  def start_link(opts) do
    DynamicSupervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts), do: DynamicSupervisor.init(strategy: :one_for_one)

  @doc """
  Validates `module` and attaches the entity `entity_id`. Returns once the
  entity is ready. Options: `max_restarts` (default 3), `max_seconds`
  (default 5).
  """
  @spec attach(term(), module(), term(), keyword()) ::
          {:ok, pid()}
          | {:error,
             ContractError.t()
             | {:already_attached, term()}
             | {:init_failed, {term(), term()}}
             | {:invalid_child_specs, term()}
             | term()}
  def attach(entity_id, module, attach_data \\ nil, opts \\ []) do
    with :ok <- validate(module) do
      case DynamicSupervisor.start_child(
             __MODULE__,
             {Branch, {entity_id, module, attach_data, opts}}
           ) do
        {:ok, pid} -> {:ok, pid}
        {:error, {:shutdown, {:init_failed, _} = reason}} -> {:error, reason}
        {:error, {:shutdown, {:already_attached, _} = reason}} -> {:error, reason}
        {:error, {:shutdown, {:invalid_child_specs, _} = reason}} -> {:error, reason}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @doc "Detaches `entity_id`, stopping its subtree. Returns after it is gone."
  @spec detach(term()) :: :ok | {:error, :not_found}
  def detach(entity_id) do
    case branch(entity_id) do
      nil -> {:error, :not_found}
      pid -> DynamicSupervisor.terminate_child(__MODULE__, pid)
    end
  end

  @doc "The ready, live server of `entity_id`, or `nil`."
  @spec whereis(term()) :: pid() | nil
  def whereis(entity_id), do: live(AlchemyCore.Entity, entity_id)

  @doc "`:running` when ready, `:restarting` when attached but not ready, else `:not_found`."
  @spec status(term()) :: :running | :restarting | :not_found
  def status(entity_id) do
    cond do
      whereis(entity_id) -> :running
      branch(entity_id) -> :restarting
      true -> :not_found
    end
  end

  defp branch(entity_id), do: live(Branch, entity_id)

  defp live(prefix, entity_id) do
    case Registry.lookup(@registry, {prefix, entity_id}) do
      [{pid, _value}] -> if Process.alive?(pid), do: pid
      [] -> nil
    end
  end

  defp validate(module) do
    case Code.ensure_loaded(module) do
      {:module, ^module} ->
        case Enum.reject(Alchemy.Entity.required_callbacks(), fn {name, arity} ->
               function_exported?(module, name, arity)
             end) do
          [] -> :ok
          missing -> {:error, %ContractError{module: module, missing: missing}}
        end

      {:error, _reason} ->
        {:error, %ContractError{module: module, reason: :not_loaded}}
    end
  end
end
