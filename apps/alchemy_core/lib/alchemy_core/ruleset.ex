defmodule AlchemyCore.Ruleset do
  @moduledoc """
  Facade over the ruleset selected at boot.

  Each call reads the active registration with
  `AlchemyCore.PluginRegistry.active(:ruleset)` and forwards to its module
  in the caller's process. It never enumerates registrations. When no
  ruleset is active, every call returns an `Alchemy.Ruleset.Error` with
  reason `:unavailable`.

  The facade is pure: it never writes components, persists, or emits
  events. `resolve/3` returns change requests and events for the calling
  entity handler to apply. Failures are `Alchemy.Ruleset.Error` values,
  which carry no change requests.
  """

  alias Alchemy.Ruleset.{Error, Resolution}
  alias AlchemyCore.PluginRegistry

  @character_fields [:ruleset_id, :ruleset_version]

  @doc "Returns the identity and versions of the ruleset selected at boot."
  @spec active_version() ::
          {:ok,
           %{ruleset_id: atom(), ruleset_version: pos_integer(), content_version: pos_integer()}}
          | {:error, Error.t()}
  def active_version do
    with {:ok, registration} <- active() do
      module = registration.module

      {:ok,
       %{
         ruleset_id: module.id(),
         ruleset_version: module.version(),
         content_version: module.content_version()
       }}
    end
  end

  @doc "Returns the active ruleset's character creation steps."
  @spec creation_steps() :: {:ok, [map()]} | {:error, Error.t()}
  def creation_steps do
    with {:ok, registration} <- active() do
      {:ok, registration.module.creation_steps()}
    end
  end

  @doc """
  Validates a rules-owned character record.

  The record must carry `:ruleset_id` and `:ruleset_version` matching the
  active ruleset. A missing or mismatched one is reported by name before the
  ruleset is called.
  """
  @spec validate_character(map()) :: :ok | {:error, Error.t()}
  def validate_character(character) when is_map(character) do
    with {:ok, registration} <- active(),
         :ok <- require_fields(character, registration),
         module = registration.module,
         :ok <- check_ruleset_id(character, module.id(), registration),
         :ok <- check_version(character, :ruleset_version, module.version(), registration) do
      case registration.module.validate_character(character) do
        :ok -> :ok
        {:error, reason} -> ruleset_error(reason, registration)
      end
    end
  end

  @doc "Returns values the active ruleset derives from `snapshot`."
  @spec derive(map()) :: {:ok, map()} | {:error, Error.t()}
  def derive(snapshot) do
    with {:ok, registration} <- active() do
      case registration.module.derive(snapshot) do
        {:ok, derived} -> {:ok, derived}
        {:error, reason} -> ruleset_error(reason, registration)
      end
    end
  end

  @doc """
  Resolves `intent` against `snapshot` and `roll_context`.

  Undeclared action or effect identifiers and ruleset or content version
  mismatches are rejected before the ruleset runs.
  """
  @spec resolve(map(), map(), map()) :: {:ok, Resolution.t()} | {:error, Error.t()}
  def resolve(intent, snapshot, roll_context) when is_map(intent) do
    with {:ok, registration} <- active(),
         :ok <- check_intent(intent, registration) do
      registration.module.resolve(intent, snapshot, roll_context)
      |> normalize_resolution(registration)
    end
  end

  defp active do
    case PluginRegistry.active(:ruleset) do
      {:ok, registration} -> {:ok, registration}
      :error -> {:error, %Error{reason: :unavailable, detail: :no_active_ruleset}}
    end
  end

  defp require_fields(character, registration) do
    case Enum.find(@character_fields, &(not Map.has_key?(character, &1))) do
      nil -> :ok
      field -> error(registration, reason: :missing_field, field: field)
    end
  end

  defp check_intent(intent, registration) do
    module = registration.module

    with {:ok, action} <- fetch_descriptor(intent, :action, registration),
         {:ok, effects} <- fetch_effects(intent, registration),
         :ok <- check_ruleset_id(intent, module.id(), registration),
         :ok <- check_version(intent, :ruleset_version, module.version(), registration),
         :ok <- check_version(intent, :content_version, module.content_version(), registration),
         :ok <- check_known(action, module.action_kinds(), :unknown_action, registration) do
      Enum.reduce_while(effects, :ok, fn effect, :ok ->
        case check_known(effect, module.effect_kinds(), :unknown_effect, registration) do
          :ok -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)
    end
  end

  defp fetch_descriptor(intent, field, registration) do
    case Map.get(intent, field) do
      %{id: id, version: version} = descriptor when is_atom(id) and is_integer(version) ->
        {:ok, descriptor}

      other ->
        error(registration, reason: :invalid_intent, field: field, detail: other)
    end
  end

  defp fetch_effects(intent, registration) do
    case Map.fetch(intent, :effects) do
      {:ok, effects} when is_list(effects) ->
        if Enum.all?(effects, &match?(%{id: _, version: _}, &1)) do
          {:ok, effects}
        else
          error(registration, reason: :invalid_intent, field: :effects, detail: effects)
        end

      {:ok, other} ->
        error(registration, reason: :invalid_intent, field: :effects, detail: other)

      :error ->
        error(registration, reason: :invalid_intent, field: :effects, detail: :missing)
    end
  end

  defp check_ruleset_id(intent, expected, registration) do
    case Map.fetch(intent, :ruleset_id) do
      {:ok, ^expected} ->
        :ok

      {:ok, actual} ->
        error(registration,
          reason: :ruleset_mismatch,
          field: :ruleset_id,
          expected: expected,
          actual: actual
        )

      :error ->
        error(registration, reason: :invalid_intent, field: :ruleset_id, detail: :missing)
    end
  end

  defp check_version(intent, field, expected, registration) do
    case Map.fetch(intent, field) do
      {:ok, ^expected} ->
        :ok

      {:ok, actual} ->
        error(registration,
          reason: version_mismatch(field),
          field: field,
          expected: expected,
          actual: actual
        )

      :error ->
        error(registration, reason: :invalid_intent, field: field, detail: :missing)
    end
  end

  defp version_mismatch(:ruleset_version), do: :ruleset_version_mismatch
  defp version_mismatch(:content_version), do: :content_version_mismatch

  defp check_known(%{id: id, version: version}, kinds, reason, registration) do
    if Enum.any?(kinds, &match?(%{id: ^id, version: ^version}, &1)) do
      :ok
    else
      error(registration, reason: reason, id: id, version: version)
    end
  end

  defp normalize_resolution({:ok, %Resolution{} = resolution}, _registration)
       when is_list(resolution.change_requests) and is_list(resolution.events) and
              is_list(resolution.traces),
       do: {:ok, resolution}

  defp normalize_resolution(
         {:ok, %{outcome: outcome, change_requests: changes, events: events} = result},
         registration
       )
       when is_list(changes) and is_list(events) do
    case Map.get(result, :traces, []) do
      traces when is_list(traces) ->
        {:ok,
         %Resolution{outcome: outcome, change_requests: changes, events: events, traces: traces}}

      _ ->
        error(registration, reason: :invalid_resolution, detail: result)
    end
  end

  defp normalize_resolution({:error, reason}, registration),
    do: ruleset_error(reason, registration)

  defp normalize_resolution(other, registration),
    do: error(registration, reason: :invalid_resolution, detail: other)

  defp ruleset_error(%Error{} = error, _registration), do: {:error, error}

  defp ruleset_error(reason, registration),
    do: error(registration, reason: :ruleset_error, detail: reason)

  defp error(registration, fields) do
    {:error, struct!(Error, [registration: {registration.owner, registration.key}] ++ fields)}
  end
end
