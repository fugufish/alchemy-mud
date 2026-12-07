defmodule AlchemyCore.Notifier.Worker do
  @moduledoc false
  use GenServer

  alias AlchemyCore.Notifier.{Delivery, Poller, Store}

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: opts[:name])

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    {:ok, %{opts: opts, parent: hd(Process.get(:"$ancestors"))}}
  end

  @impl true
  def handle_info(:work, state) do
    opts = state.opts
    repo = opts[:repo] || Alchemy.Repo

    claimed? =
      try do
        cap_ms = Store.inbound_cap_ms()

        case Store.claim(repo, opts[:lease_ms], opts[:outbound_ttl_ms], ready?(), cap_ms) do
          :none ->
            false

          row ->
            Poller.emit(:claimed, row)

            if row.direction == "inbound" and row.age_ms < cap_ms and not ready?() do
              Store.postpone(repo, row.id, row.lease_owner, opts[:retry_base_ms])
            else
              deliver(repo, row, opts, state.parent)
            end

            true
        end
      rescue
        error ->
          outage(state, error)
          false
      catch
        :exit, :shutdown ->
          exit(:shutdown)

        kind, reason ->
          outage(state, {kind, reason})
          false
      end

    GenServer.cast(opts[:poller], {:idle, self(), claimed?})
    {:noreply, state}
  end

  def handle_info({:EXIT, parent, _reason}, %{parent: parent} = state),
    do: {:stop, :shutdown, state}

  def handle_info({:EXIT, _pid, _reason}, state), do: {:noreply, state}
  def handle_info({token, _result}, state) when is_reference(token), do: {:noreply, state}

  defp ready? do
    Process.whereis(AlchemyCore.EventBus) != nil and
      Process.whereis(AlchemyCore.EventBus.Subscriptions) != nil
  end

  defp deliver(repo, row, opts, parent) do
    delivery =
      struct!(Delivery, %{
        id: row.id,
        direction: row.direction,
        route_key: row.route_key,
        sequence: row.sequence,
        message_type: row.message_type,
        payload: row.payload,
        schema_version: row.schema_version,
        session_id: row.session_id,
        incarnation: row.session_incarnation
      })

    {module, arg} = opts[:receiver] || {Delivery, nil}

    case call_receiver(module, delivery, arg, opts[:receiver_timeout_ms], parent) do
      :abandoned ->
        :ok

      {:failed, reason} ->
        fail(repo, row, reason, opts)

      {:returned, :ok} ->
        case Store.ack(repo, row.id, row.lease_owner) do
          :none -> :ok
          updated -> Poller.emit(:acked, updated)
        end

      {:returned, {:error, :closed_session}} when row.direction == "outbound" ->
        Store.postpone(repo, row.id, row.lease_owner, opts[:retry_base_ms])

      {:returned, {:error, :closed_session}} ->
        fail(repo, row, :closed_session, opts)

      {:returned, {:error, reason}} ->
        if postpone?(row, reason) do
          Store.postpone(repo, row.id, row.lease_owner, opts[:retry_base_ms])
        else
          fail(repo, row, reason, opts)
        end

      {:returned, other} ->
        fail(repo, row, {:invalid_receiver_return, other}, opts)
    end
  end

  defp call_receiver(module, delivery, arg, timeout_ms, parent) do
    caller = self()
    token = make_ref()

    {pid, ref} =
      :erlang.spawn_opt(
        fn -> send(caller, {token, module.deliver(delivery, arg)}) end,
        [:link, :monitor]
      )

    outcome =
      receive do
        {^token, value} -> {:returned, value}
        {:DOWN, ^ref, :process, ^pid, :killed} -> :abandoned
        {:DOWN, ^ref, :process, ^pid, reason} -> {:failed, {:receiver_exit, reason}}
        {:EXIT, ^parent, _reason} -> exit(:shutdown)
      after
        timeout_ms ->
          Process.exit(pid, :kill)

          receive do
            {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
          end

          {:failed, :timeout}
      end

    Process.unlink(pid)
    Process.demonitor(ref, [:flush])
    outcome
  end

  defp postpone?(%{direction: "inbound", age_ms: age}, reason),
    do:
      age < Store.inbound_cap_ms() and
        (reason == :entity_restarting or match?({:route_down, _}, reason))

  defp postpone?(_, _), do: false

  defp fail(repo, row, reason, opts) do
    case Store.fail(
           repo,
           row.id,
           row.lease_owner,
           reason,
           opts[:max_attempts],
           opts[:retry_base_ms]
         ) do
      :none ->
        :ok

      updated ->
        Poller.emit(:failed, updated)
        if updated.state == "dead_letter", do: Poller.emit(:dead_lettered, updated)
    end
  end

  defp outage(state, error), do: GenServer.cast(state.opts[:poller], {:outage, error})
end
