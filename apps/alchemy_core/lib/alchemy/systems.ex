defmodule Alchemy.Systems do
  @moduledoc """
  Query helpers for systems that act on many entities.

  **A system never changes component data directly.** It queries the entity
  index for ids, then emits an event to each `{:entity, id}`. Each entity
  applies the change in its own `handle_event/2` through
  `Alchemy.Entity.Components`. This module therefore has no function that
  writes components.

  Events are sent with `AlchemyCore.EventBus.emit/1` only, never `dispatch`:
  a handler cannot nest a dispatch (`{:error, :nested_dispatch}`), and every
  `:scheduled_systems` or `:event_handlers` handler runs inside a handled
  event. The bus drops events for absent or restarting entities, as `emit/1`
  documents. Code that is not inside a handler may still `dispatch/2` to the
  ids returned by `with_components/1`.

  Queries read the single-node, in-memory `AlchemyCore.Entity.Index`, which
  covers ready entities only. For entities that are saved but not loaded, use
  `AlchemyCore.Entity.Store.Query` explicitly.

  A `:scheduled_systems` handler that regenerates health:

  ```elixir
  defmodule MyPlugin.Regen do
    @behaviour Alchemy.EventHandler

    @impl true
    def handle_event(%Alchemy.Event{type: :system_tick}, _config) do
      attrs = %{
        type: :regen,
        schema_version: 1,
        source: {:system, :regen},
        payload: %{amount: 1}
      }

      case Alchemy.Systems.emit_matching(:health, attrs) do
        {:ok, _sent} -> :ok
        {:error, reason, _sent} -> {:error, reason}
      end
    end
  end
  ```

  `attrs` is a map, a keyword list, or a 1-arity function from id to either.
  It must not contain `:target`; the helper sets it. Each emitting function
  returns `{:ok, sent_ids}`, or `{:error, reason, sent_ids}` after the first
  `emit/1` error, where `sent_ids` are the ids already emitted to.
  """

  alias AlchemyCore.Entity.Index
  alias AlchemyCore.EventBus

  @type id :: term()
  @type attrs :: map() | keyword() | (id() -> map() | keyword())
  @type result :: {:ok, [id()]} | {:error, term(), [id()]}

  @doc "Returns the ids of ready entities that have every listed component key."
  @spec with_components([atom()]) :: [id()]
  defdelegate with_components(keys), to: Index

  @doc "Returns the ids of the ready children of `parent_id`."
  @spec children_of(id()) :: [id()]
  defdelegate children_of(parent_id), to: Index

  @doc "Emits to every ready entity that has all the given component keys."
  @spec emit_matching(atom() | [atom()], attrs()) :: result()
  def emit_matching(keys, attrs) do
    keys |> List.wrap() |> Index.with_components() |> emit_each(attrs)
  end

  @doc "Emits to each ready child of `container_id`."
  @spec emit_children(id(), attrs()) :: result()
  def emit_children(container_id, attrs) do
    container_id |> Index.children_of() |> emit_each(attrs)
  end

  @doc "Emits to each id in `ids`."
  @spec emit_each([id()], attrs()) :: result()
  def emit_each(ids, attrs) do
    attrs_for = attrs_fun(attrs)

    Enum.reduce_while(ids, {:ok, []}, fn id, {:ok, sent} ->
      event = Map.put(attrs_for.(id), :target, {:entity, id})

      case EventBus.emit(event) do
        {:ok, _event} -> {:cont, {:ok, [id | sent]}}
        {:error, reason} -> {:halt, {:error, reason, Enum.reverse(sent)}}
      end
    end)
    |> case do
      {:ok, sent} -> {:ok, Enum.reverse(sent)}
      error -> error
    end
  end

  defp attrs_fun(fun) when is_function(fun, 1), do: fn id -> to_map(fun.(id)) end

  defp attrs_fun(attrs) do
    map = to_map(attrs)
    fn _id -> map end
  end

  defp to_map(attrs) when is_map(attrs), do: reject_target(attrs)

  defp to_map(attrs) when is_list(attrs) do
    if Keyword.keyword?(attrs), do: reject_target(Map.new(attrs)), else: invalid(attrs)
  end

  defp to_map(attrs), do: invalid(attrs)

  defp reject_target(%{target: _}),
    do: raise(ArgumentError, ":target is set by Alchemy.Systems and must not be supplied")

  defp reject_target(attrs), do: attrs

  defp invalid(attrs),
    do:
      raise(
        ArgumentError,
        "expected attrs to be a map, keyword list, or 1-arity function, got: #{inspect(attrs)}"
      )
end
