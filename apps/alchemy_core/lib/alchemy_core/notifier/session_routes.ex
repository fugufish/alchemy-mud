defmodule AlchemyCore.Notifier.SessionRoutes do
  @moduledoc """
  Local bindings from an exact `{session_id, incarnation}` to a connection pid.

  `bind/3` replaces any previous connection for that same pair and marks that
  previous holder superseded. A repeat bind by the current holder stays
  idempotent. Binding a new incarnation of a session drops every other
  binding of that session and marks every retained identity for that session
  superseded, including a connection that already unbound: the newest bind
  wins. A connection pid's incarnation is fixed for the pid's whole life. The
  identity and its monitor stay after `unbind` and after another connection
  takes the session. Binding that pid to a different pair returns
  `{:error, :already_bound}` and changes nothing. A pid that unbound itself
  may bind its original pair again until another connection binds that
  session. A superseded pid may not: any later bind, including its original
  pair, returns `{:error, :superseded}` and does not evict the holder. The
  identity is cleared only when the pid exits.

  `unbind/2` removes the active pair only when the caller is the bound
  connection, so a delayed unbind from a replaced connection leaves the
  replacement in place. `unbind/3` applies the same check to an explicit pid.
  A connection exit clears that pid's identity and any binding still pointing
  at it.

  `bind/4` also records the `Alchemy.Outbound` module that delivers frames to
  the pid, and `bind/3` records the default `AlchemyCore.Connection`. Like its
  incarnation, a pid's module is fixed for the pid's whole life. The holder
  may repeat a bind with the same module. A bind of that pid with a different
  module, including a `bind/3` on a pid first bound with another module,
  returns `{:error, :module_mismatch}` and changes nothing. The superseded,
  already-bound and idempotency rules above are checked first. The module is
  cleared when the pid exits. `lookup/2` returns `{:ok, pid}` and
  `lookup_receiver/2` returns `{:ok, {pid, module}}`; both return `:error`
  when the pair has no binding.

  Because a pid cannot move to another incarnation, a lookup followed by
  the bound module's `push/2` reaches that incarnation's connection or a dead pid.
  Lookup and push are not serialized with replacement, so a superseded but
  still-live connection may receive a message of its own incarnation that was
  already in flight. It can never receive another incarnation's message.
  Connections must close promptly when superseded. For a dead pid the default
  `AlchemyCore.Connection` receiver returns `{:error, :closed}`, which outbound
  delivery postpones as a non-chargeable `:closed_session`. For other modules
  the result depends on the callback and is classified as documented in
  `AlchemyCore.Notifier.Delivery`; a dead pid can then also surface as a
  charged `{:receiver_exit, reason}`. The same `:closed_session` error on an
  inbound delivery is a charged failure.

  The registry lives on one node. In v1 the outbound worker pool runs on this
  same node, where these bindings exist. A second delivery node is unsupported.
  """

  use GenServer

  def start_link(_opts), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)

  def bind(session_id, incarnation, pid),
    do: bind(session_id, incarnation, pid, AlchemyCore.Connection)

  def bind(session_id, incarnation, pid, module) when is_atom(module),
    do: GenServer.call(__MODULE__, {:bind, {session_id, incarnation}, pid, module})

  def unbind(session_id, incarnation), do: unbind(session_id, incarnation, self())

  def unbind(session_id, incarnation, pid) when is_pid(pid),
    do: GenServer.call(__MODULE__, {:unbind, {session_id, incarnation}, pid})

  def lookup(session_id, incarnation),
    do: GenServer.call(__MODULE__, {:lookup, {session_id, incarnation}})

  def lookup_receiver(session_id, incarnation),
    do: GenServer.call(__MODULE__, {:lookup_receiver, {session_id, incarnation}})

  @impl true
  def init(_), do: {:ok, %{bindings: %{}, identities: %{}, monitors: %{}, modules: %{}}}

  @impl true
  def handle_call({:bind, {session_id, _incarnation} = key, pid, module}, _from, state)
      when is_pid(pid) do
    case Map.get(state.identities, pid) do
      {:superseded, _key} ->
        {:reply, {:error, :superseded}, state}

      {:current, ^key} ->
        case Map.fetch!(state.modules, pid) do
          ^module ->
            {:reply, :ok, state |> drop_session(session_id, pid) |> put_binding(key, pid)}

          _other ->
            {:reply, {:error, :module_mismatch}, state}
        end

      nil ->
        {:reply, :ok, state |> drop_session(session_id, pid) |> track(key, pid, module)}

      {:current, _other} ->
        {:reply, {:error, :already_bound}, state}
    end
  end

  def handle_call({:unbind, key, pid}, _from, state) do
    state =
      case Map.get(state.bindings, key) do
        ^pid -> drop_binding(state, key)
        _ -> state
      end

    {:reply, :ok, state}
  end

  def handle_call({:lookup, key}, _from, state) do
    case Map.get(state.bindings, key) do
      pid when is_pid(pid) -> {:reply, {:ok, pid}, state}
      _ -> {:reply, :error, state}
    end
  end

  def handle_call({:lookup_receiver, key}, _from, state) do
    case Map.get(state.bindings, key) do
      pid when is_pid(pid) -> {:reply, {:ok, {pid, Map.fetch!(state.modules, pid)}}, state}
      _ -> {:reply, :error, state}
    end
  end

  @impl true
  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    case Map.get(state.monitors, pid) do
      ^ref -> {:noreply, forget_pid(state, pid)}
      _ -> {:noreply, state}
    end
  end

  defp drop_session(state, session_id, holder) do
    state
    |> drop_session_bindings(session_id)
    |> supersede_other_identities(session_id, holder)
  end

  defp drop_session_bindings(state, session_id) do
    Enum.reduce(state.bindings, state, fn
      {{^session_id, _incarnation} = key, _pid}, state -> drop_binding(state, key)
      {_key, _pid}, state -> state
    end)
  end

  # Skip the pid taking the binding. Every other retained identity for this
  # session is superseded, including the previous holder of the same pair and
  # pids that unbound earlier.
  defp supersede_other_identities(state, session_id, holder) do
    Enum.reduce(state.identities, state, fn
      {^holder, _identity}, state ->
        state

      {pid, {:current, {^session_id, _incarnation}}}, state ->
        mark_superseded(state, pid)

      {_pid, _identity}, state ->
        state
    end)
  end

  defp mark_superseded(state, pid) do
    case Map.get(state.identities, pid) do
      {:current, key} ->
        %{state | identities: Map.put(state.identities, pid, {:superseded, key})}

      _ ->
        state
    end
  end

  defp drop_binding(state, key), do: %{state | bindings: Map.delete(state.bindings, key)}

  defp put_binding(state, key, pid), do: %{state | bindings: Map.put(state.bindings, key, pid)}

  defp track(state, key, pid, module) do
    ref = Process.monitor(pid)

    %{
      put_binding(state, key, pid)
      | identities: Map.put(state.identities, pid, {:current, key}),
        monitors: Map.put(state.monitors, pid, ref),
        modules: Map.put(state.modules, pid, module)
    }
  end

  defp forget_pid(state, pid) do
    {identity, identities} = Map.pop(state.identities, pid)
    {_ref, monitors} = Map.pop(state.monitors, pid)
    modules = Map.delete(state.modules, pid)
    key = identity_key(identity)

    bindings =
      if key != nil and Map.get(state.bindings, key) == pid do
        Map.delete(state.bindings, key)
      else
        state.bindings
      end

    %{state | bindings: bindings, identities: identities, monitors: monitors, modules: modules}
  end

  defp identity_key({:current, key}), do: key
  defp identity_key({:superseded, key}), do: key
  defp identity_key(_), do: nil
end
