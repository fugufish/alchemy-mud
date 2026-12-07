defmodule AlchemyCore.ComponentFixtures do
  @moduledoc false

  # Plain modules, no behaviour: this suite compiles before Alchemy.Component exists.

  defmodule Health do
    @moduledoc false

    def key, do: :health
    def schema_version, do: 1
    def persistence, do: :durable

    def cast(%{hp: n}) when is_integer(n) and n >= 0, do: {:ok, %{hp: n}}
    def cast(%{"hp" => n}) when is_integer(n) and n >= 0, do: {:ok, %{hp: n}}

    def cast(map) when is_map(map) do
      if Map.has_key?(map, :hp) or Map.has_key?(map, "hp") do
        {:error, :invalid}
      else
        {:error, :missing_hp}
      end
    end

    def cast(_), do: {:error, :invalid}
    def upgrade(_, _), do: {:error, :not_versioned}
  end

  defmodule Focus do
    @moduledoc false

    def key, do: :focus
    def schema_version, do: 1
    def persistence, do: :durable

    def cast(%{points: n}) when is_integer(n) and n >= 0, do: {:ok, %{points: n}}
    def cast(%{"points" => n}) when is_integer(n) and n >= 0, do: {:ok, %{points: n}}
    def cast(_), do: {:error, :invalid}
    def upgrade(_, _), do: {:error, :not_versioned}
  end

  defmodule Aura do
    @moduledoc false

    def key, do: :aura
    def schema_version, do: 1
    def persistence, do: :transient

    def cast(%{name: name}) when is_binary(name), do: {:ok, %{name: name}}
    def cast(%{"name" => name}) when is_binary(name), do: {:ok, %{name: name}}
    def cast(_), do: {:error, :invalid}
    def upgrade(_, _), do: {:error, :not_versioned}
  end

  defmodule Versioned do
    @moduledoc false

    @steps :alchemy_component_fixture_versioned

    def key, do: :versioned
    def schema_version, do: 3
    def persistence, do: :durable

    def cast(%{step: step}) when is_integer(step), do: {:ok, %{step: step}}
    def cast(%{"step" => step}) when is_integer(step), do: {:ok, %{step: step}}
    def cast(_), do: {:error, :invalid}

    def upgrade(from, data) when from in [1, 2] do
      Process.put(@steps, Process.get(@steps, []) ++ [from])
      {:ok, Map.put(data, "step", from + 1)}
    end

    def upgrade(from, _), do: {:error, {:bad_version, from}}
  end

  defmodule Broken do
    @moduledoc false

    def key, do: :broken
    def schema_version, do: 2
    def persistence, do: :durable

    def cast(%{ok: true}), do: {:ok, %{ok: true}}
    def cast(%{"ok" => true}), do: {:ok, %{ok: true}}
    def cast(_), do: {:error, :invalid}

    def upgrade(1, _), do: {:error, :cannot_upgrade}
    def upgrade(_, _), do: {:error, :not_versioned}
  end

  defmodule Poison do
    @moduledoc false

    def key, do: :poison
    def schema_version, do: 1
    def persistence, do: :durable

    def cast(_), do: {:ok, %{value: {:not, :json}}}
    def upgrade(_, _), do: {:error, :not_versioned}
  end
end
