defmodule Alchemy.Entity.Components do
  @moduledoc """
  An entity's in-memory component state.

  `data` maps each component key to its cast, atom-key map. `modules` maps
  each key to its `Alchemy.Component` module, and keeps a deleted key's
  module until a successful save drops it. `dirty` is the set of keys written
  since the last save; it is the persistence record only.

  `put/3`, `update/3`, and `delete/2` are the only validating writes.
  `restore/1` builds already-cast state on load.

  ## Index membership

  Inside an entity's own server, these writes also update that entity's
  `AlchemyCore.Entity.Index` membership (component keys only, never values).
  Outside an entity server, as in `Alchemy.Entity.Spawn` or the store, they
  are pure. Spawned entities are seeded automatically from
  `attach_data.components`; `track/1` is for a struct that entity code builds
  elsewhere, such as a caller-side load. Membership follows writes: a callback
  that discards a struct it wrote can leave the index out of sync.

  A system never changes component data directly. It queries the index and
  emits events, and each entity applies the change in its own `handle_event/2`
  through this module.
  """

  alias AlchemyCore.Entity.Index

  defstruct data: %{}, modules: %{}, dirty: MapSet.new()

  @type t :: %__MODULE__{
          data: %{atom() => map()},
          modules: %{atom() => module()},
          dirty: MapSet.t(atom())
        }

  @doc "Returns empty component state."
  @spec new() :: t()
  def new, do: %__MODULE__{}

  @doc """
  Replaces the component's data with `module.cast(data)` and marks it dirty.

  A cast error is returned unchanged and the state is not modified.
  """
  @spec put(t(), module(), map()) :: {:ok, t()} | {:error, term()}
  def put(%__MODULE__{} = components, module, data) do
    with {:ok, cast} <- module.cast(data) do
      components = write(components, module, cast)
      Index.track_put(module.key())
      {:ok, components}
    end
  end

  @doc """
  Applies `fun` to the component's current in-memory map and casts the result.

  A missing key is `{:error, :missing}`. A cast error leaves the state
  unchanged.
  """
  @spec update(t(), module(), (map() -> map())) :: {:ok, t()} | {:error, term()}
  def update(%__MODULE__{data: data} = components, module, fun) when is_function(fun, 1) do
    case Map.fetch(data, module.key()) do
      {:ok, current} -> put(components, module, fun.(current))
      :error -> {:error, :missing}
    end
  end

  @doc """
  Removes the component's data and marks its key dirty so save deletes it.

  The module stays in `modules`. Deleting a key that is absent and not dirty
  returns the same state.
  """
  @spec delete(t(), module()) :: {:ok, t()}
  def delete(%__MODULE__{data: data, modules: modules, dirty: dirty} = components, module) do
    key = module.key()

    if Map.has_key?(data, key) or MapSet.member?(dirty, key) do
      components = %{
        components
        | data: Map.delete(data, key),
          modules: Map.put(modules, key, module),
          dirty: MapSet.put(dirty, key)
      }

      Index.track_delete(key)
      {:ok, components}
    else
      {:ok, components}
    end
  end

  @doc "Returns the in-memory data, keyed by component key."
  @spec state(t()) :: %{atom() => map()}
  def state(%__MODULE__{data: data}), do: data

  @doc "Returns the keys written since the last save."
  @spec dirty(t()) :: MapSet.t(atom())
  def dirty(%__MODULE__{dirty: dirty}), do: dirty

  @doc """
  Builds loaded state from `{module, cast_data, dirty?}` entries.

  The data must already be cast; `cast/1` is not called.
  """
  @spec restore([{module(), map(), boolean()}]) :: t()
  def restore(entries) when is_list(entries) do
    entries
    |> Enum.reduce(new(), fn {module, cast_data, dirty?}, components ->
      key = module.key()

      %{
        components
        | data: Map.put(components.data, key, cast_data),
          modules: Map.put(components.modules, key, module),
          dirty: if(dirty?, do: MapSet.put(components.dirty, key), else: components.dirty)
      }
    end)
    |> tap(&Index.track_all(Map.keys(&1.data)))
  end

  @doc """
  Records `components`' keys as the calling entity's index membership and
  returns it unchanged. Outside an entity server it does nothing.
  """
  @spec track(t()) :: {:ok, t()}
  def track(%__MODULE__{data: data} = components) do
    Index.track_all(Map.keys(data))
    {:ok, components}
  end

  defp write(%__MODULE__{} = components, module, cast) do
    key = module.key()

    %{
      components
      | data: Map.put(components.data, key, cast),
        modules: Map.put(components.modules, key, module),
        dirty: MapSet.put(components.dirty, key)
    }
  end
end
