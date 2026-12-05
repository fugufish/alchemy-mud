defmodule AlchemyCore.EventBus.HandlerError do
  @moduledoc """
  A failed event handler call.

  `kind` is `:error` when the handler returned `{:error, reason}` or an
  unexpected value (`reason` is then `{:bad_return, value}`), `:raise` when it
  raised (`reason` is the exception), `:throw` when it threw, and `:exit` when
  it exited. `stacktrace` is `[]` for a returned error.
  """

  defexception [:subscription_id, :owner, :event_id, :kind, :reason, stacktrace: []]

  @type kind :: :error | :raise | :throw | :exit

  @type t :: %__MODULE__{
          subscription_id: term(),
          owner: atom() | nil,
          event_id: binary() | nil,
          kind: kind(),
          reason: term(),
          stacktrace: Exception.stacktrace()
        }

  @impl true
  def message(%__MODULE__{} = error) do
    owner = if error.owner, do: " of plugin #{inspect(error.owner)}", else: ""

    "event handler #{inspect(error.subscription_id)}#{owner} failed on event " <>
      "#{inspect(error.event_id)}: #{describe(error.kind, error.reason)}"
  end

  defp describe(:raise, exception) when is_exception(exception) do
    "raised #{inspect(exception.__struct__)}: #{Exception.message(exception)}"
  end

  defp describe(:error, reason), do: "returned error #{inspect(reason)}"
  defp describe(:throw, value), do: "threw #{inspect(value)}"
  defp describe(:exit, reason), do: "exited with #{inspect(reason)}"
  defp describe(kind, reason), do: "#{kind} #{inspect(reason)}"
end
