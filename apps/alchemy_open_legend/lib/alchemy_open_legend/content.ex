defmodule AlchemyOpenLegend.Content.Error do
  @moduledoc "Error returned when neutral content cannot be adapted."

  @type t :: %__MODULE__{
          reason: atom(),
          id: term(),
          key: atom() | nil,
          capability: term(),
          kind: term(),
          detail: term()
        }

  defexception [:reason, :id, :key, :capability, :kind, :detail]

  @impl Exception
  def message(%__MODULE__{detail: detail}) when is_binary(detail), do: detail

  def message(%__MODULE__{} = error) do
    base = "content #{inspect(error.id)} for configured ruleset key #{inspect(error.key)}"

    case error.reason do
      :no_active_ruleset -> "#{base} has no active ruleset"
      :unsupported_kind -> "#{base} has unsupported kind #{inspect(error.kind)}"
      :unknown_capability -> "#{base} does not contain capability #{inspect(error.capability)}"
      :invalid_arguments -> "#{base} has invalid adapter arguments: #{inspect(error.detail)}"
    end
  end
end

defmodule AlchemyOpenLegend.Content do
  @moduledoc """
  Translation of neutral content into intents for the selected ruleset.

  The intent also carries `:tags` from the capability, in addition to the
  fields required by `Alchemy.Ruleset.intent/0`.
  """

  @supported_kinds [:spell, :item, :npc]

  @spec supported_kind?(term()) :: boolean()
  def supported_kind?(kind), do: kind in @supported_kinds

  @spec adapt(
          Alchemy.Content.t(),
          Alchemy.Content.capability(),
          Alchemy.Plugin.Registration.t() | nil,
          keyword()
        ) ::
          {:ok, Alchemy.Content.t(), Alchemy.Ruleset.intent()} | {:error, Error.t()}
  def adapt(content, capability, registration, opts \\ []),
    do: AlchemyOpenLegend.Content.Adapter.adapt(content, capability, registration, opts)
end
