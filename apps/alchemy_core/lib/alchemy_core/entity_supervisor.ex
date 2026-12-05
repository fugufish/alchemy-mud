defmodule AlchemyCore.EntitySupervisor do
  @moduledoc """
  The entity root: a `DynamicSupervisor` of one `AlchemyCore.Entity.Branch`
  per attached entity. Branches are `:temporary`, so an entity failure never
  restarts the root or any other core service.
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
             | {:invalid_child_specs, {:duplicate_id, term()}}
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
