defmodule Alchemy.Outbound do
  @moduledoc """
  Behaviour for a module that delivers outbound presentation frames to a
  receiver pid.

  `push/2` delivers a `frame/0` to that pid. A frame is `{:text, text}` or
  `{:data, name, payload}` (`Alchemy.Data.t/0`). Receivers must accept both
  shapes. A receiver that cannot render a `{:data, name, payload}` frame
  drops it and returns `:ok`, not an error. Return `:ok` once the receiver
  accepted the frame, `{:error, :closed}` when the receiver is gone, or
  `{:error, reason}` for any other failure. An implementation that finds
  the receiver dead by its own means, for example through a monitor or a
  failed send to a registry, must return `{:error, :closed}` and must not
  exit.

  The module is chosen per binding. `AlchemyCore.Notifier.SessionRoutes.bind/4`
  records it beside the bound pid, and `bind/3` records the default Telnet
  connection module. Receivers of different kinds can therefore be bound on
  the same node at the same time, and each receives frames through its own
  module. A pid keeps its module for its whole life.

  Outbound delivery maps `:ok` to an ack, and `{:error, :closed}` or
  `{:error, :closed_session}` to a non-chargeable closed session that is
  postponed. Any other error is a charged failure. When the callback lets an exit escape, delivery classifies
  it by the exit reason alone. A gone-process reason (`:noproc`, `:normal`,
  `:shutdown`, `{:shutdown, _}`, `:killed` or `:noconnection`) in a
  `GenServer`, `:gen_server` or `:gen` call context that names the bound pid
  is a closed session. Every other exit is a charged
  `{:error, {:receiver_exit, reason}}`: bare `:shutdown` or `:noproc` with no
  call context, `:timeout`, custom reasons, and calls to another process.
  A dead bound pid is therefore not by itself a closed session: an exit with
  any other reason is charged even if the pid has died. Raises are not caught.

  The default Telnet connection module catches every call exit in its `push/2`
  and returns `{:error, :closed}`, including timeouts and crash reasons. For
  those bindings such failures stay non-chargeable closed sessions, as they
  were before this behaviour existed.
  """

  @typedoc """
  An outbound presentation frame.

  `{:text, text}` is plain text. `Alchemy.Data.t/0` is a structured data term.
  """
  @type frame :: {:text, String.t()} | Alchemy.Data.t()

  @callback push(pid(), frame()) :: :ok | {:error, :closed} | {:error, term()}
end
