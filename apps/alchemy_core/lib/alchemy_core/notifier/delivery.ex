defmodule AlchemyCore.Notifier.Delivery do
  @moduledoc "Validated delivery value passed to notifier receivers."
  alias AlchemyCore.Notifier.SessionRoutes

  defstruct [
    :id,
    :direction,
    :route_key,
    :sequence,
    :message_type,
    :payload,
    :schema_version,
    :session_id,
    :incarnation
  ]

  def deliver(
        %__MODULE__{direction: "inbound", message_type: :command, schema_version: 1} = delivery,
        nil
      ) do
    payload = Map.put(delivery.payload, "queue_message_id", delivery.id)

    attrs = %{
      type: :command,
      schema_version: 1,
      source: :notifier,
      topic: :command,
      payload: payload
    }

    case AlchemyCore.EventBus.dispatch(attrs) do
      {:ok, _, _} -> :ok
      {:error, reason} -> {:error, reason}
      other -> {:error, {:unexpected_dispatch, other}}
    end
  end

  def deliver(
        %__MODULE__{direction: "outbound", message_type: :presentation, schema_version: 1} =
          delivery,
        nil
      ) do
    with {:ok, frame} <- presentation_frame(delivery.payload) do
      case SessionRoutes.lookup(delivery.session_id, delivery.incarnation) do
        {:ok, pid} ->
          case AlchemyCore.Connection.push(pid, frame) do
            :ok -> :ok
            {:error, :closed} -> {:error, :closed_session}
            {:error, reason} -> {:error, reason}
          end

        :error ->
          {:error, :closed_session}
      end
    end
  end

  def deliver(_, nil), do: {:error, :unsupported_message}

  defp presentation_frame(%{"text" => text}) when is_binary(text), do: {:ok, {:text, text}}
  defp presentation_frame(_), do: {:error, :unsupported_presentation}
end
