defmodule AlchemyCore.ContentCompatibility.Error do
  @moduledoc "Validation error for a neutral content record."

  @type reason ::
          :missing_compatibility
          | :ruleset_mismatch
          | :unknown_action
          | :unknown_effect
          | :content_version_mismatch
          | :no_active_ruleset
          | :invalid_record

  @type t :: %__MODULE__{
          reason: reason(),
          id: term(),
          key: atom() | nil,
          declared: atom() | nil,
          expected: term(),
          actual: term(),
          detail: term()
        }

  defexception [:reason, :id, :key, :declared, :expected, :actual, :detail]

  @impl Exception
  def message(%__MODULE__{} = error) do
    base = "content #{inspect(error.id)} for configured ruleset key #{inspect(error.key)}"

    case error.reason do
      :missing_compatibility ->
        "#{base} has ruleset references but no ruleset_id declaration"

      :ruleset_mismatch ->
        "#{base} declares ruleset_id #{inspect(error.declared)}; active ruleset id is #{inspect(error.expected)}"

      :unknown_action ->
        "#{base} uses unknown action #{inspect(error.actual)}#{advertised_versions(error.expected)}"

      :unknown_effect ->
        "#{base} uses unknown effect #{inspect(error.actual)}#{advertised_versions(error.expected)}"

      :content_version_mismatch ->
        "#{base} has content version #{inspect(error.actual)}; expected #{inspect(error.expected)}"

      :no_active_ruleset ->
        "#{base} has no active ruleset"

      :invalid_record ->
        "#{base} is invalid: #{inspect(error.detail)}"
    end
  end

  defp advertised_versions([_ | _] = versions),
    do: "; advertised versions: #{inspect(versions)}"

  defp advertised_versions(_), do: ""
end

defmodule AlchemyCore.ContentCompatibility do
  @moduledoc """
  Pure validation of a complete content batch against the selected ruleset.

  Validation never publishes content or calls the ruleset resolver.
  """

  alias AlchemyCore.ContentCompatibility.Error

  @doc "Validates the entire batch without publishing or resolving content."
  @spec validate(term(), Alchemy.Plugin.Registration.t() | nil, atom()) ::
          {:ok, [Alchemy.Content.t()]} | {:error, Error.t()}
  def validate(records, registration, key) do
    if proper_list?(records) do
      validate_list(records, registration, key)
    else
      {:error, %Error{reason: :invalid_record, id: nil, key: key, detail: {:not_a_list, records}}}
    end
  end

  defp validate_list([], _registration, _key), do: {:ok, []}

  defp validate_list([first | _], nil, key),
    do: {:error, %Error{reason: :no_active_ruleset, id: content_id(first), key: key}}

  defp validate_list(records, %{module: module}, key) do
    Enum.reduce_while(records, MapSet.new(), fn record, seen ->
      with :ok <- validate_record(record, module, key),
           :ok <- unique_id(record, seen, key) do
        {:cont, MapSet.put(seen, record.id)}
      else
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
    |> case do
      {:error, error} -> {:error, error}
      _seen -> {:ok, records}
    end
  end

  defp validate_list([first | _], _registration, key),
    do: {:error, %Error{reason: :no_active_ruleset, id: content_id(first), key: key}}

  defp proper_list?([]), do: true
  defp proper_list?([_ | tail]), do: proper_list?(tail)
  defp proper_list?(_), do: false

  defp unique_id(%{id: id} = record, seen, key) do
    if MapSet.member?(seen, id) do
      error(:invalid_record, record, key, detail: {:duplicate_id, id})
    else
      :ok
    end
  end

  defp validate_record(record, module, key) do
    with :ok <- validate_shape(record, key),
         :ok <- validate_identity(record, module.id(), key),
         :ok <- validate_version(record, module.content_version(), key),
         :ok <- validate_capabilities(record, module, key) do
      :ok
    end
  end

  defp validate_shape(record, key) when not is_map(record),
    do: error(:invalid_record, record, key, detail: :shape)

  defp validate_shape(record, key) do
    cond do
      not Map.has_key?(record, :id) or not is_atom(Map.get(record, :kind)) or
        is_nil(Map.get(record, :kind)) or not is_integer(Map.get(record, :content_version)) or
        record.content_version <= 0 or
          (Map.has_key?(record, :ruleset_id) and not is_atom(record.ruleset_id)) ->
        error(:invalid_record, record, key, detail: :shape)

      not is_map(Map.get(record, :ruleset_refs, %{})) ->
        error(:invalid_record, record, key, detail: :ruleset_refs)

      not proper_list?(Map.get(record, :capabilities)) ->
        error(:invalid_record, record, key, detail: :capabilities)

      true ->
        case Enum.find_index(record.capabilities, &(not valid_capability?(&1))) do
          nil -> :ok
          index -> error(:invalid_record, record, key, detail: {:capability, index})
        end
    end
  end

  defp valid_capability?(%{action: action, effects: effects, tags: tags, target: target}) do
    valid_descriptor?(action) and proper_list?(effects) and
      Enum.all?(effects, &valid_descriptor?/1) and proper_list?(tags) and
      Enum.all?(tags, &is_atom/1) and is_map(target)
  end

  defp valid_capability?(_), do: false

  defp valid_descriptor?(%{id: id, version: version}),
    do: is_atom(id) and is_integer(version) and version > 0

  defp valid_descriptor?(_), do: false

  defp validate_identity(record, expected, key) do
    cond do
      map_size(Map.get(record, :ruleset_refs, %{})) > 0 and is_nil(Map.get(record, :ruleset_id)) ->
        error(:missing_compatibility, record, key)

      not is_nil(Map.get(record, :ruleset_id)) and record.ruleset_id != expected ->
        error(:ruleset_mismatch, record, key,
          declared: record.ruleset_id,
          expected: expected
        )

      true ->
        :ok
    end
  end

  defp validate_version(%{content_version: expected}, expected, _key), do: :ok

  defp validate_version(record, expected, key) do
    error(:content_version_mismatch, record, key,
      expected: expected,
      actual: record.content_version
    )
  end

  defp validate_capabilities(record, module, key) do
    actions = module.action_kinds()
    effects = module.effect_kinds()

    Enum.reduce_while(record.capabilities, :ok, fn capability, :ok ->
      with :ok <- known(capability.action, actions, :unknown_action, record, key),
           :ok <- validate_effects(capability.effects, effects, record, key) do
        {:cont, :ok}
      else
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp validate_effects(effects, advertised, record, key) do
    Enum.reduce_while(effects, :ok, fn effect, :ok ->
      case known(effect, advertised, :unknown_effect, record, key) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp known(%{id: id, version: version} = descriptor, advertised, reason, record, key) do
    versions =
      for %{id: ^id, version: advertised_version} <- advertised,
          do: advertised_version

    if version in versions do
      :ok
    else
      error(reason, record, key, actual: descriptor, expected: Enum.sort(Enum.uniq(versions)))
    end
  end

  defp error(reason, record, key, details \\ []) do
    {:error, struct!(Error, [reason: reason, id: content_id(record), key: key] ++ details)}
  end

  defp content_id(%{id: id}), do: id
  defp content_id(_), do: nil
end
