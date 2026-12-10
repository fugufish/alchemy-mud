defmodule AlchemyOpenLegend.Content.Adapter do
  @moduledoc "Builds a versioned ruleset intent from a neutral capability."

  alias AlchemyCore.ContentCompatibility
  alias AlchemyOpenLegend.Content
  alias AlchemyOpenLegend.Content.Error

  @spec adapt(
          Alchemy.Content.t(),
          Alchemy.Content.capability(),
          Alchemy.Plugin.Registration.t() | nil,
          keyword()
        ) ::
          {:ok, Alchemy.Content.t(), Alchemy.Ruleset.intent()} | {:error, Error.t()}
  def adapt(content, capability, registration, opts \\ [])

  def adapt(content, _capability, nil, _opts),
    do: {:error, %Error{reason: :no_active_ruleset, id: content_id(content)}}

  def adapt(
        %{id: id, kind: kind, capabilities: capabilities} = content,
        capability,
        %{
          key: key,
          module: module
        } = registration,
        opts
      )
      when is_atom(module) and not is_nil(module) and is_list(capabilities) and is_list(opts) do
    cond do
      not Content.supported_kind?(kind) ->
        {:error, %Error{reason: :unsupported_kind, id: id, key: key, kind: kind}}

      capability not in capabilities ->
        {:error, %Error{reason: :unknown_capability, id: id, key: key, capability: capability}}

      not Keyword.keyword?(opts) ->
        {:error, %Error{reason: :invalid_arguments, id: id, key: key, detail: :options}}

      true ->
        # The supplied active registration provides the configured key without reading application state.
        with {:ok, [_]} <- ContentCompatibility.validate([content], registration, key) do
          intent =
            %{
              action: capability.action,
              effects: capability.effects,
              tags: capability.tags,
              target: capability.target,
              ruleset_id: module.id(),
              ruleset_version: module.version(),
              content_version: module.content_version()
            }
            |> put_actor(opts)

          {:ok, content, intent}
        else
          {:error, error} ->
            {:error,
             %Error{
               reason: error.reason,
               id: error.id,
               key: error.key,
               detail: Exception.message(error)
             }}
        end
    end
  end

  def adapt(content, _capability, _registration, _opts),
    do: {:error, %Error{reason: :invalid_arguments, id: content_id(content), detail: :shape}}

  defp put_actor(intent, opts) do
    case Keyword.fetch(opts, :actor) do
      {:ok, actor} -> Map.put(intent, :actor, actor)
      :error -> intent
    end
  end

  defp content_id(%{id: id}), do: id
  defp content_id(_), do: nil
end
