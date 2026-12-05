defmodule AlchemyCore.Entity.ContractError do
  @moduledoc """
  Returned by `AlchemyCore.EntitySupervisor.attach/4` when a module does not
  implement the `Alchemy.Entity` callbacks. `reason` is `:missing_callbacks`
  with the missing `{name, arity}` pairs in `missing`, or `:not_loaded`.
  """

  defexception [:module, reason: :missing_callbacks, missing: []]

  @type t :: %__MODULE__{
          module: module(),
          reason: :missing_callbacks | :not_loaded,
          missing: [{atom(), arity()}]
        }

  @impl true
  def message(%__MODULE__{module: module, reason: :not_loaded}) do
    "entity module #{inspect(module)} could not be loaded"
  end

  def message(%__MODULE__{module: module, missing: missing}) do
    callbacks = Enum.map_join(missing, ", ", fn {name, arity} -> "#{name}/#{arity}" end)
    "entity module #{inspect(module)} is missing Alchemy.Entity callbacks: #{callbacks}"
  end
end
