defmodule AlchemyCore.EventBusHelpers do
  @moduledoc false

  @doc """
  Returns a process-unique atom. Tests use it for types and subscription ids.
  """
  def unique(prefix) when is_atom(prefix) do
    :"#{prefix}_#{System.unique_integer([:positive])}"
  end

  @doc """
  Builds a valid root envelope. Pass a map to override fields.
  """
  def envelope(overrides \\ %{}) when is_map(overrides) do
    Map.merge(
      %{
        type: unique(:type),
        schema_version: 1,
        source: {:system, :test},
        target: make_ref(),
        payload: %{}
      },
      overrides
    )
  end

  def event_new(attrs), do: apply(Alchemy.Event, :new, [attrs])

  def dispatch(attrs), do: apply(AlchemyCore.EventBus, :dispatch, [attrs])

  def emit(attrs), do: apply(AlchemyCore.EventBus, :emit, [attrs])

  def subscribe(spec), do: apply(AlchemyCore.EventBus, :subscribe, [spec])

  def install_plugin_handlers(registrations) do
    apply(AlchemyCore.EventBus, :install_plugin_handlers, [registrations])
  end

  def subscriptions_match(event) do
    apply(AlchemyCore.EventBus.Subscriptions, :match, [event])
  end

  def subscriber_resolve(entry) do
    apply(AlchemyCore.EventBus.Subscriber, :resolve, [entry])
  end

  def subscriber_deliver(entry, pid, event) do
    apply(AlchemyCore.EventBus.Subscriber, :deliver, [entry, pid, event])
  end

  @doc """
  Unsubscribes when the bus API exists. Missing cleanup functions stay quiet
  so a red test fails on the call under test.
  """
  def on_exit_unsubscribe(id) do
    ExUnit.Callbacks.on_exit(fn -> unsubscribe_if_exported(id) end)
    id
  end

  def unsubscribe_if_exported(id) do
    if exported?(AlchemyCore.EventBus, :unsubscribe, 1) do
      apply(AlchemyCore.EventBus, :unsubscribe, [id])
    else
      :ok
    end
  end

  def on_exit_clear_plugins do
    ExUnit.Callbacks.on_exit(fn -> install_if_exported([]) end)
    :ok
  end

  def install_if_exported(registrations) do
    if exported?(AlchemyCore.EventBus, :install_plugin_handlers, 1) do
      apply(AlchemyCore.EventBus, :install_plugin_handlers, [registrations])
    else
      :ok
    end
  end

  @doc """
  Attaches one telemetry handler that forwards events to `test_pid`, and
  detaches it when the test exits.
  """
  def attach_forwarder(test_pid, event_names) when is_pid(test_pid) and is_list(event_names) do
    id = unique(:telemetry)

    :ok =
      apply(:telemetry, :attach_many, [
        id,
        event_names,
        &__MODULE__.forward_telemetry/4,
        test_pid
      ])

    ExUnit.Callbacks.on_exit(fn -> apply(:telemetry, :detach, [id]) end)
    id
  end

  @doc false
  def forward_telemetry(event, measurements, metadata, test_pid) do
    send(test_pid, {:telemetry, event, measurements, metadata})
  end

  @doc """
  Starts a barrier that holds handler calls until `release/1`.
  """
  def start_barrier do
    pid = spawn(fn -> barrier_loop(false, []) end)

    ExUnit.Callbacks.on_exit(fn ->
      if Process.alive?(pid), do: Process.exit(pid, :kill)
    end)

    pid
  end

  def release(barrier) when is_pid(barrier), do: send(barrier, :release)

  @doc """
  Returns a 1-arity handler that reports `{:blocked, pid, event}` and waits
  on `barrier`. Once released, later calls proceed and `after_release/1`
  runs. The barrier callback's return is the handler return.
  """
  def blocking_handler(test_pid, barrier, after_release \\ fn _event -> :ok end)
      when is_pid(test_pid) and is_pid(barrier) and is_function(after_release, 1) do
    fn event ->
      send(test_pid, {:blocked, self(), event})
      wait_for_release(barrier)
      after_release.(event)
    end
  end

  defp wait_for_release(barrier) do
    send(barrier, {:wait, self()})

    receive do
      {:released, ^barrier} -> :ok
    end
  end

  defp barrier_loop(false, waiting) do
    receive do
      :release ->
        Enum.each(waiting, &send(&1, {:released, self()}))
        barrier_loop(true, [])

      {:wait, from} ->
        barrier_loop(false, [from | waiting])
    end
  end

  defp barrier_loop(true, _waiting) do
    receive do
      :release ->
        barrier_loop(true, [])

      {:wait, from} ->
        send(from, {:released, self()})
        barrier_loop(true, [])
    end
  end

  defp exported?(module, function, arity) do
    Code.ensure_loaded?(module) and function_exported?(module, function, arity)
  end
end
