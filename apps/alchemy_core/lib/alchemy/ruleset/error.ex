defmodule Alchemy.Ruleset.Error do
  @moduledoc """
  Actionable failure returned by `AlchemyCore.Ruleset`.

  `reason` says what went wrong. The other fields name what to fix:

    * `:unavailable` - no ruleset is active. `detail` says why.
    * `:missing_field` - `field` is absent from a character record.
    * `:invalid_intent` - `field` of the intent is absent or malformed.
    * `:unknown_action` / `:unknown_effect` - `id` at `version` is not
      declared by the active ruleset.
    * `:ruleset_mismatch` - intent `ruleset_id` `actual` is not `expected`.
    * `:ruleset_version_mismatch` / `:content_version_mismatch` - the
      caller supplied `actual`; the active ruleset declares `expected`.
    * `:invalid_resolution` - the ruleset returned a malformed result.
      `detail` holds it.
    * `:ruleset_error` - the ruleset itself refused. `detail` holds its
      reason.

  `registration` names the active `{owner, key}` when one is known. An error
  never carries change requests.
  """

  defexception [:reason, :field, :id, :version, :expected, :actual, :registration, :detail]

  @type t :: %__MODULE__{
          reason: atom(),
          field: atom() | nil,
          id: atom() | nil,
          version: pos_integer() | nil,
          expected: term(),
          actual: term(),
          registration: {atom(), term()} | nil,
          detail: term()
        }

  @impl true
  def message(%__MODULE__{} = error) do
    describe(error) <> registration_suffix(error.registration)
  end

  defp describe(%{reason: :unavailable, detail: detail}),
    do: "no ruleset is active (#{inspect(detail)})"

  defp describe(%{reason: :missing_field, field: field}),
    do: "character record is missing required field #{inspect(field)}"

  defp describe(%{reason: :invalid_intent, field: field, detail: detail}),
    do: "intent field #{inspect(field)} is missing or malformed: #{inspect(detail)}"

  defp describe(%{reason: :unknown_action, id: id, version: version}),
    do: "unknown action #{inspect(id)} at version #{inspect(version)}"

  defp describe(%{reason: :unknown_effect, id: id, version: version}),
    do: "unknown effect #{inspect(id)} at version #{inspect(version)}"

  defp describe(%{reason: :ruleset_mismatch, expected: expected, actual: actual}),
    do: "ruleset_id #{inspect(actual)} does not match active ruleset #{inspect(expected)}"

  defp describe(%{reason: :ruleset_version_mismatch, expected: expected, actual: actual}),
    do: "ruleset_version #{inspect(actual)} does not match active version #{inspect(expected)}"

  defp describe(%{reason: :content_version_mismatch, expected: expected, actual: actual}),
    do: "content_version #{inspect(actual)} does not match active version #{inspect(expected)}"

  defp describe(%{reason: :invalid_resolution, detail: detail}),
    do: "ruleset returned a malformed resolution: #{inspect(detail)}"

  defp describe(%{reason: reason, detail: detail}),
    do: "ruleset failed with #{inspect(reason)}: #{inspect(detail)}"

  defp registration_suffix(nil), do: ""

  defp registration_suffix({owner, key}),
    do: " (registration #{inspect(key)} owned by #{inspect(owner)})"
end
