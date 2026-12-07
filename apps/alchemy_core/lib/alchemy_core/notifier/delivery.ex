defmodule AlchemyCore.Notifier.Delivery do
  @moduledoc """
  Validated delivery value passed to notifier receivers.

  `id` is the stable queue message id. Inbound dispatch copies it to
  `payload["queue_message_id"]` so consumers can deduplicate retries. Outbound
  delivery pushes `{:text, text}` only to the pid bound to that exact session
  id and incarnation. A connection pid keeps that incarnation until the pid
  exits, including after unbind or after a newer incarnation drops its
  binding, so the lookup and the following push reach that connection or a
  dead pid. Lookup and push are not serialized with replacement, so a
  superseded but still-live connection may receive a message of its own
  incarnation that was already in flight. It can never receive another
  incarnation's message. Connections must close promptly when superseded.
  `Connection.push/2` returns `{:error, :closed}` for a dead pid, and that
  result is a non-chargeable `{:error, :closed_session}`. A missing binding
  is the same error.
  """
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
