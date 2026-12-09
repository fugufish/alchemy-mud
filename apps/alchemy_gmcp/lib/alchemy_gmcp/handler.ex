defmodule AlchemyGmcp.Handler do
  @moduledoc """
  Negotiates Telnet option 201 and turns GMCP subnegotiations into session frames.

  `AlchemyTelnet.QMethod` is the only option-201 state. `init/1` always
  offers `WILL 201`. `DO 201` settles the local side to `{:yes, _}`.
  `DONT 201` settles it to `{:no, _}` and clears `Core.Supports`. `WILL 201`
  is refused with `DONT 201`, so the remote side stays off. `WONT 201` and
  an offer timeout send nothing. Another option is ignored.

  While the local side is `{:yes, _}`, a deliverable `SB 201` body becomes
  exactly one frame:

      {:gmcp, %{
        message: binary(),
        data: :absent | {:json, term()},
        supports: %{optional(String.t()) => nil | non_neg_integer()},
        supported: boolean(),
        core: nil | :hello | :set | :add | :remove
      }}

  `message` is the raw bytes before the first `0x20`, original case kept.
  `data` is `:absent` when that space is missing. `{:json, nil}` is JSON
  `null`, which is distinct from `:absent`. `supports` is the map after
  this message. Keys are downcased package names. A value is a version, or
  `nil` when the client omitted one. `Core.Supports.Set` replaces the map,
  `.Add` merges, and `.Remove` deletes by package. Names are compared
  case-insensitively. Set or Add that would store more than
  `AlchemyGmcp.Message.max_supports/0` keys (256) leaves the map unchanged,
  and the frame is still emitted. `supported` is membership of this message
  against the updated map. `core` is the case-insensitive Core kind.

  Every `SB 201` is claimed. A rejected name, invalid JSON, or a body
  received while the local side is not `{:yes, _}` returns
  `{:frames, [], state}` and does not change supports. Lines, commands, and
  every other option's subnegotiation return `{:pass, state}`.

  `encode/2` accepts `{:alchemy_gmcp, :send, body}` when `body` is a
  binary. While the local side is `{:yes, _}` it emits `IAC SB 201`, with
  each `0xFF` in the body doubled. Otherwise it returns no bytes, and the
  connection skips the empty write. It also claims a supported
  `{:data, name, payload}` while option 201 is on, and returns `:pass` in
  every other case, including `{:text, _}`.

  `AlchemyGmcp.send/3` queues through `AlchemyCore.Connection.push/2`. Do
  not call it from `Alchemy.Session.handle_frame/2`. That callback runs
  inside the connection process, and `push/2` is a `GenServer.call` to the
  same process, so the call deadlocks. Return the term from
  `AlchemyGmcp.outbound/1` or `outbound/2` in the callback's message list.
  Callers outside the connection, including a test, use `send/2` or
  `send/3`.
  """

  @behaviour Alchemy.Protocol.Handler

  alias Alchemy.Data
  alias AlchemyCore.Telnet.Encoder
  alias AlchemyGmcp.Message
  alias AlchemyGmcp.Outbound
  alias AlchemyTelnet.QMethod

  @gmcp 201

  @impl true
  def options, do: [@gmcp]

  @impl true
  def init(opts) do
    {q, outs} = QMethod.request(QMethod.new(), :us, @gmcp, :enable)
    {:ok, %{q: q, supports: %{}, notify: Keyword.get(opts, :notify)}, outs}
  end

  @impl true
  def negotiate({verb, @gmcp} = event, state) when verb in [:will, :wont, :do, :dont, :timeout] do
    {q, outs} = step(event, state.q)
    # Supports are kept only while :us is {:yes, _}. A DONT that leaves :yes clears them.
    supports = if enabled?(q), do: state.supports, else: %{}
    state = %{state | q: q, supports: supports}

    notify(state.notify, {:alchemy_gmcp, :negotiated, event, QMethod.state(q, side(verb), @gmcp)})

    {:ok, state, outs}
  end

  def negotiate(_event, state), do: {:ok, state, []}

  @impl true
  def decode({:subnegotiation, @gmcp, body}, state) do
    if enabled?(state.q) do
      decode_enabled(body, state)
    else
      {:frames, [], state}
    end
  end

  def decode(_event, state), do: {:pass, state}

  @impl true
  def encode({:alchemy_gmcp, :send, body}, state) when is_binary(body) do
    bytes =
      if enabled?(state.q) do
        Encoder.command(:subnegotiation, {@gmcp, body})
      else
        []
      end

    {:ok, bytes, state}
  end

  # Name validity runs before supports. `supported?/2` downcases the name and
  # raises on invalid UTF-8.
  def encode({:data, name, payload}, state) do
    with true <- enabled?(state.q),
         true <- Data.valid_name?(name),
         true <- Message.supported?(state.supports, name),
         {:ok, body} <- build_data(name, payload) do
      {:ok, Encoder.command(:subnegotiation, {@gmcp, body}), state}
    else
      _ -> :pass
    end
  end

  def encode(_message, _state), do: :pass

  defp build_data(name, payload) do
    Outbound.build(name, payload)
  rescue
    _ -> :pass
  end

  defp step({:do, @gmcp} = event, q), do: QMethod.inbound(q, event, true)
  defp step({:dont, @gmcp} = event, q), do: QMethod.inbound(q, event, true)
  defp step({:will, @gmcp} = event, q), do: QMethod.inbound(q, event, false)
  defp step({:wont, @gmcp} = event, q), do: QMethod.inbound(q, event, false)
  defp step({:timeout, @gmcp}, q), do: QMethod.timeout(q, :us, @gmcp)

  defp side(:do), do: :us
  defp side(:dont), do: :us
  defp side(:timeout), do: :us
  defp side(:will), do: :him
  defp side(:wont), do: :him

  defp enabled?(q), do: match?({:yes, _}, QMethod.state(q, :us, @gmcp))

  defp decode_enabled(body, state) do
    case Message.split(body) do
      {:ok, message, data} ->
        core = Message.core(message)
        supports = Message.apply_supports(state.supports, core, data)

        frame = %{
          message: message,
          data: data,
          supports: supports,
          supported: Message.supported?(supports, message),
          core: core
        }

        notify(state.notify, {:alchemy_gmcp, :decoded, frame})
        {:frames, [{:gmcp, frame}], %{state | supports: supports}}

      :ignore ->
        {:frames, [], state}
    end
  end

  defp notify(pid, message) when is_pid(pid), do: send(pid, message)
  defp notify(_notify, _message), do: :ok
end
