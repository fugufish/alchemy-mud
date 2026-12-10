defmodule AlchemyCore.Notifier.Delivery do
  @moduledoc """
  Validated delivery value passed to notifier receivers.

  A custom receiver is configured as `receiver: {module, arg}` on
  `AlchemyCore.Notifier.start_link/1` and implements
  `deliver(%AlchemyCore.Notifier.Delivery{}, arg)`. Return `:ok` only after the
  message has been accepted; return `{:error, reason}` for a failed delivery.
  Exceptions, exits, timeouts and other return values are treated as delivery
  failures. A successful return is acknowledged only if the worker still owns
  the lease, so the callback can run again after lease loss. The struct fields
  are `id`, `direction`, `route_key`, `sequence`, `message_type`, `payload`,
  `schema_version`, `session_id`, and `incarnation`; the last two are `nil` for
  inbound messages.

  `id` is the stable queue message id. Inbound dispatch copies it to
  `payload["queue_message_id"]` so consumers can deduplicate retries. Outbound
  delivery pushes one presentation frame only to the pid bound to that exact
  session id and incarnation. A binary `"text"` payload becomes
  `{:text, text}` and is matched first. A payload with `"package"` and
  `"data"` becomes `{:data, name, data}` when `Alchemy.Data.valid_name?/1`
  accepts the package value; the data value may be any JSON term, including
  `null`. Any other shape, including an invalid name or a missing `"data"`
  key, is `{:error, :unsupported_presentation}`. A connection pid keeps that
  incarnation until the pid exits, including after unbind or after a newer
  incarnation drops its binding, so the lookup and the following push reach
  that connection or a dead pid. Lookup and push are not serialized with
  replacement, so a superseded but still-live connection may receive a
  message of its own incarnation that was already in flight. It can never
  receive another incarnation's message. Connections must close promptly
  when superseded.

  Outbound delivery dispatches per binding: it looks up the pid and the
  `Alchemy.Outbound` module recorded for it by
  `AlchemyCore.Notifier.SessionRoutes.bind/4` (`bind/3` records the default
  Telnet connection module) and calls `module.push(pid, frame)`. Results map
  as follows:

    * `:ok` is `:ok`.
    * A missing binding, `{:error, :closed}` and `{:error, :closed_session}`
      are a non-chargeable `{:error, :closed_session}`, which the worker
      postpones.
    * An exit whose reason is `:noproc`, `:normal`, `:shutdown`,
      `{:shutdown, _}`, `:killed` or `:noconnection`, wrapped in a
      `GenServer`, `:gen_server` or `:gen` call context that names the bound
      pid, is also `{:error, :closed_session}`.
    * Any other exit is a charged `{:error, {:receiver_exit, reason}}`. This
      includes bare `:shutdown` or `:noproc` with no call context, `:timeout`,
      custom reasons, and calls to another process. Exits are classified by
      reason alone, never by checking whether the pid is still alive, so a
      dead bound pid is not by itself a closed session: a callback that
      times out after the pid died is still charged.
    * Any other `{:error, reason}` is returned unchanged and charged.
    * Raises and non-conforming returns are not caught and are charged by the
      worker.

  The default Telnet connection module catches every call exit in its own
  `push/2`, timeouts and crash reasons included, and returns
  `{:error, :closed}`. For bindings made with `bind/3` those failures therefore
  stay non-chargeable closed sessions, as before per-binding dispatch.

  An inbound delivery that returns `{:error, :closed_session}` is a
  charged failure: inbound rows have no TTL, so postponing that error would
  retry forever.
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
      case SessionRoutes.lookup_receiver(delivery.session_id, delivery.incarnation) do
        {:ok, {pid, module}} -> push(module, pid, frame)
        :error -> {:error, :closed_session}
      end
    end
  end

  def deliver(_, nil), do: {:error, :unsupported_message}

  defp push(module, pid, frame) do
    case module.push(pid, frame) do
      :ok -> :ok
      {:error, :closed} -> {:error, :closed_session}
      {:error, :closed_session} -> {:error, :closed_session}
      {:error, reason} -> {:error, reason}
    end
  catch
    :exit, reason ->
      if closed_exit?(reason, pid),
        do: {:error, :closed_session},
        else: {:error, {:receiver_exit, reason}}
  end

  @call_modules [GenServer, :gen_server, :gen]

  defp closed_exit?({reason, {mod, :call, [pid | _]}}, pid) when mod in @call_modules,
    do: gone_reason?(reason)

  defp closed_exit?(_reason, _pid), do: false

  defp gone_reason?(reason) when reason in [:noproc, :normal, :shutdown, :killed, :noconnection],
    do: true

  defp gone_reason?({:shutdown, _}), do: true
  defp gone_reason?(_), do: false

  defp presentation_frame(%{"text" => text}) when is_binary(text), do: {:ok, {:text, text}}

  defp presentation_frame(%{"package" => name, "data" => data}) do
    if Alchemy.Data.valid_name?(name),
      do: {:ok, {:data, name, data}},
      else: {:error, :unsupported_presentation}
  end

  defp presentation_frame(_), do: {:error, :unsupported_presentation}
end
