defmodule Alchemy.Dice.Request do
  @moduledoc """
  A validated roll request for `Alchemy.Dice.roll/2`.

  Callers may pass a plain map of this shape; `new/1` validates it and fills
  in the defaults:

      %{
        groups: [%{count: pos_integer, sides: pos_integer,
                   explode: boolean \\\\ false, advantage: integer \\\\ 0}],
        modifiers: [%{source: atom | String.t(), value: integer}] \\\\ [],
        target: integer | nil \\\\ nil,
        context: %{ruleset_version: pos_integer, action_id: String.t(),
                   actor_id: term}
      }

  Input limits, checked in this order before anything is drawn:

  | `field`      | Valid values                                                  |
  |--------------|---------------------------------------------------------------|
  | `:groups`    | a list of 1-16 group maps                                     |
  | `:count`     | integer 1-100                                                 |
  | `:sides`     | integer 1-1_000_000                                           |
  | `:explode`   | boolean                                                       |
  | `:advantage` | integer -100..100                                             |
  | `:modifiers` | a list of 0-32 maps; `value` an integer -1_000_000..1_000_000 and `source` an atom or a binary of at most 64 bytes |
  | `:target`    | `nil` or an integer -1_000_000_000..1_000_000_000             |
  | `:context`   | a map; `ruleset_version` a positive integer, `action_id` a binary, and `actor_id` present |

  A violation returns `{:error, %Alchemy.Dice.Error{reason: :invalid_request,
  field: field, detail: offending_value}}`.
  """

  alias Alchemy.Dice.{Error, Rng}

  @enforce_keys [:groups, :context]
  defstruct groups: [], modifiers: [], target: nil, context: nil

  @type group :: %{
          count: pos_integer(),
          sides: pos_integer(),
          explode: boolean(),
          advantage: integer()
        }
  @type modifier :: %{source: atom() | String.t(), value: integer()}
  @type context :: %{ruleset_version: pos_integer(), action_id: String.t(), actor_id: term()}
  @type t :: %__MODULE__{
          groups: [group()],
          modifiers: [modifier()],
          target: integer() | nil,
          context: context()
        }

  @max_groups 16
  @max_count 100
  @max_advantage 100
  @max_modifiers 32
  @max_modifier_value 1_000_000
  @max_source_bytes 64
  @max_target 1_000_000_000

  @doc "Validates a request map (or request) and returns it with defaults filled in."
  @spec new(map() | t()) :: {:ok, t()} | {:error, Error.t()}
  def new(%__MODULE__{} = request), do: request |> Map.from_struct() |> new()

  def new(request) when is_map(request) do
    with {:ok, groups} <- groups(Map.get(request, :groups)),
         {:ok, modifiers} <- modifiers(Map.get(request, :modifiers, [])),
         {:ok, target} <- target(Map.get(request, :target)),
         {:ok, context} <- context(Map.get(request, :context)) do
      {:ok, %__MODULE__{groups: groups, modifiers: modifiers, target: target, context: context}}
    end
  end

  def new(other), do: invalid(:groups, other)

  defp groups(groups)
       when is_list(groups) and groups != [] and length(groups) <= @max_groups do
    collect(groups, &group/1)
  end

  defp groups(groups), do: invalid(:groups, groups)

  defp group(group) when is_map(group) do
    count = Map.get(group, :count)
    sides = Map.get(group, :sides)
    explode = Map.get(group, :explode, false)
    advantage = Map.get(group, :advantage, 0)
    max_sides = Rng.max_sides()

    cond do
      not (is_integer(count) and count in 1..@max_count) ->
        invalid(:count, count)

      not (is_integer(sides) and sides in 1..max_sides) ->
        invalid(:sides, sides)

      not is_boolean(explode) ->
        invalid(:explode, explode)

      not (is_integer(advantage) and advantage in -@max_advantage..@max_advantage) ->
        invalid(:advantage, advantage)

      true ->
        {:ok, %{count: count, sides: sides, explode: explode, advantage: advantage}}
    end
  end

  defp group(group), do: invalid(:groups, group)

  defp modifiers(modifiers) when is_list(modifiers) and length(modifiers) <= @max_modifiers do
    collect(modifiers, &modifier/1)
  end

  defp modifiers(modifiers), do: invalid(:modifiers, modifiers)

  defp modifier(%{source: source, value: value})
       when is_integer(value) and value in -@max_modifier_value..@max_modifier_value and
              (is_atom(source) or
                 (is_binary(source) and byte_size(source) <= @max_source_bytes)) do
    {:ok, %{source: source, value: value}}
  end

  defp modifier(modifier), do: invalid(:modifiers, modifier)

  defp target(nil), do: {:ok, nil}

  defp target(target) when is_integer(target) and target in -@max_target..@max_target,
    do: {:ok, target}

  defp target(target), do: invalid(:target, target)

  defp context(%{ruleset_version: version, action_id: action_id} = context)
       when is_integer(version) and version > 0 and is_binary(action_id) and
              is_map_key(context, :actor_id) do
    {:ok, %{ruleset_version: version, action_id: action_id, actor_id: context.actor_id}}
  end

  defp context(context), do: invalid(:context, context)

  defp collect(items, fun) do
    items
    |> Enum.reduce_while({:ok, []}, fn item, {:ok, acc} ->
      case fun.(item) do
        {:ok, value} -> {:cont, {:ok, [value | acc]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      error -> error
    end
  end

  defp invalid(field, detail),
    do: {:error, %Error{reason: :invalid_request, field: field, detail: detail}}
end
