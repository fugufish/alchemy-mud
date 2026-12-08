defmodule AlchemyCore.IndexFixtures do
  @moduledoc false

  alias Alchemy.Entity.Components
  alias AlchemyCore.ComponentFixtures.Health

  defmodule Mana do
    @moduledoc false
    def key, do: :mana
    def schema_version, do: 1
    def persistence, do: :transient
    def cast(%{points: n}) when is_integer(n) and n >= 0, do: {:ok, %{points: n}}
    def cast(_), do: {:error, :invalid}
  end

  defmodule IndexedEntity do
    @moduledoc false
    alias Alchemy.Entity.Components

    def init(%{components: entries}) do
      Enum.reduce_while(entries, {:ok, Components.new()}, fn {module, data}, {:ok, state} ->
        case Components.put(state, module, data) do
          {:ok, next} -> {:cont, {:ok, next}}
          error -> {:halt, {:stop, error}}
        end
      end)
    end

    def handle_event(%{payload: %{op: :put, module: module, data: data}}, state) do
      {:ok, next} = Components.put(state, module, data)
      {:ok, Components.state(next), next}
    end

    def handle_event(%{payload: %{op: :delete, module: module}}, state) do
      {:ok, next} = Components.delete(state, module)
      {:ok, Components.state(next), next}
    end

    def handle_event(%{payload: %{op: :crash}}, _state), do: raise("index fixture crash")
    def handle_event(%{payload: %{op: :read}}, state), do: {:ok, Components.state(state), state}
    def terminate(_reason, _state), do: :ok
  end

  defmodule ContainerEntity do
    @moduledoc false
    defdelegate init(data), to: IndexedEntity
    defdelegate handle_event(event, state), to: IndexedEntity
    defdelegate terminate(reason, state), to: IndexedEntity
    def container?, do: true
  end

  defmodule GuardedHealth do
    @moduledoc false
    defdelegate key(), to: Health
    defdelegate schema_version(), to: Health
    defdelegate persistence(), to: Health

    def cast(data) do
      index = AlchemyCore.Entity.Index

      if Code.ensure_loaded?(index) and function_exported?(index, :current_entity, 0) and
           apply(index, :current_entity, []) == nil do
        case :persistent_term.get({__MODULE__, :test_pid}, nil) do
          nil -> :ok
          pid -> send(pid, {:foreign_write, self()})
        end
      end

      Health.cast(data)
    end
  end

  defmodule RegenEntity do
    @moduledoc false
    alias Alchemy.Entity.Components
    alias AlchemyCore.IndexFixtures.GuardedHealth

    def init(%{components: entries}), do: IndexedEntity.init(%{components: entries})

    def handle_event(%{payload: %{op: :regen}}, state) do
      {:ok, next} =
        Components.update(state, GuardedHealth, &Map.update!(&1, :hp, fn hp -> hp + 1 end))

      {:ok, Components.state(next), next}
    end

    def handle_event(%{payload: %{op: :read}}, state), do: {:ok, Components.state(state), state}
    def terminate(_reason, _state), do: :ok
  end

  defmodule RegenSystem do
    @moduledoc false
    def handle_event(%{type: :system_tick}, %{test_pid: test_pid}) do
      result =
        apply(Alchemy.Systems, :emit_matching, [
          :health,
          fn _id ->
            %{
              type: :entity_fixture,
              schema_version: 1,
              source: {:system, :regen},
              payload: %{op: :regen}
            }
          end
        ])

      send(test_pid, {:regen_result, result})
      {:ok, result}
    end
  end

  defmodule DroppingSpawnEntity do
    @moduledoc false
    def init(%{components: components}) do
      {:ok, state} = Components.delete(components, Health)
      {:ok, state}
    end

    def handle_event(_event, state), do: {:ok, Components.state(state), state}
    def terminate(_reason, _state), do: :ok
  end
end
