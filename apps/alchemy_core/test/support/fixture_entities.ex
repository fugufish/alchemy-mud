defmodule AlchemyCore.FixtureEntities.RecordingEntity do
  def init(data), do: {:ok, data}

  def handle_event(event, %{test_pid: test_pid, active: active, max: max} = state) do
    current = :atomics.add_get(active, 1, 1)
    record_max(max, current)
    %{label: label} = event.payload
    send(test_pid, {:handling, label, self(), event.seq, event.id})

    if event.payload[:block] do
      receive do
        {:release, ^label} -> :ok
      end
    end

    :atomics.sub(active, 1, 1)
    {:ok, label, state}
  end

  def terminate(_reason, _state), do: :ok

  defp record_max(max, current) do
    previous = :atomics.get(max, 1)

    if current > previous and :atomics.compare_exchange(max, 1, previous, current) != previous do
      record_max(max, current)
    end
  end
end

defmodule AlchemyCore.FixtureEntities.FixtureChild do
  use GenServer

  def start_link(test_pid) do
    case GenServer.start_link(__MODULE__, test_pid) do
      {:ok, pid} = result ->
        send(test_pid, {:child_started, pid})
        result

      error ->
        error
    end
  end

  def init(test_pid), do: {:ok, test_pid}
  def handle_info({:exit, reason}, state), do: {:stop, reason, state}
end

defmodule AlchemyCore.FixtureEntities.ChildFailsStart do
  def start_link(_test_pid), do: {:error, :child_nope}
end

defmodule AlchemyCore.FixtureEntities.CrashingEntity do
  alias AlchemyCore.FixtureEntities.FixtureChild

  def child_specs(%{test_pid: test_pid}), do: [{FixtureChild, test_pid}]
  def init(data), do: {:ok, data}

  def handle_event(%{payload: %{crash: reason}}, _state),
    do: raise("fixture crash: #{inspect(reason)}")

  def handle_event(%{payload: %{label: label}}, state), do: {:ok, label, state}
  def terminate(_reason, _state), do: :ok
end

defmodule AlchemyCore.FixtureEntities.SlowRestartEntity do
  def init(%{test_pid: test_pid, starts: starts} = data) do
    if :counters.add(starts, 1, 1) == :ok and :counters.get(starts, 1) > 1 do
      send(test_pid, {:init, self()})

      receive do
        :go -> :ok
      end
    end

    {:ok, data}
  end

  def handle_event(%{payload: %{crash: reason}}, _state),
    do: raise("fixture crash: #{inspect(reason)}")

  def handle_event(%{payload: %{label: label}} = event, %{test_pid: test_pid} = state) do
    send(test_pid, {:handling, label, self(), event.seq, event.id})
    {:ok, label, state}
  end

  def terminate(_reason, _state), do: :ok
end

defmodule AlchemyCore.FixtureEntities.StopInitEntity do
  def init(_data), do: {:stop, :nope}
  def handle_event(_event, state), do: {:ok, :ok, state}
  def terminate(_reason, _state), do: :ok
end

defmodule AlchemyCore.FixtureEntities.ChildFailsStartEntity do
  alias AlchemyCore.FixtureEntities.{ChildFailsStart, FixtureChild}

  def child_specs(data), do: [%{id: FixtureChild, start: {ChildFailsStart, :start_link, [data]}}]
  def init(data), do: {:ok, data}
  def handle_event(_event, state), do: {:ok, :ok, state}
  def terminate(_reason, _state), do: :ok
end

defmodule AlchemyCore.FixtureEntities.MissingInit do
  def handle_event(_event, state), do: {:ok, :ok, state}
  def terminate(_reason, _state), do: :ok
end

defmodule AlchemyCore.FixtureEntities.MissingHandleEvent do
  def init(data), do: {:ok, data}
  def terminate(_reason, _state), do: :ok
end

defmodule AlchemyCore.FixtureEntities.MissingTerminate do
  def init(data), do: {:ok, data}
  def handle_event(_event, state), do: {:ok, :ok, state}
end

defmodule AlchemyCore.FixtureEntities.MissingAll do
end

defmodule AlchemyCore.FixtureEntities.RespecEntity do
  alias AlchemyCore.FixtureEntities.FixtureChild

  # Reports each call; raises once the call number reaches `raise_from`, if set.
  def child_specs(%{test_pid: test_pid, calls: calls} = data) do
    :counters.add(calls, 1, 1)
    call = :counters.get(calls, 1)
    send(test_pid, {:child_specs, call, self()})

    if data[:raise_from] && call >= data.raise_from do
      raise "fixture child_specs failure #{call}"
    end

    [{FixtureChild, test_pid}]
  end

  def init(data), do: {:ok, data}
  def handle_event(_event, state), do: {:ok, :ok, state}
  def terminate(_reason, _state), do: :ok
end

defmodule AlchemyCore.FixtureEntities.SpawnEntity do
  # Keeps the whole attach data, including its cast `%Alchemy.Entity.Components{}`,
  # as entity state. init/1 never reads the database: a spawned entity can be
  # live before its rows commit.
  def init(attach_data), do: {:ok, attach_data}
  def handle_event(%{payload: %{label: label}}, state), do: {:ok, {:spawned, label}, state}
  def terminate(_reason, _state), do: :ok
end

defmodule AlchemyCore.FixtureEntities.RaisingComponent do
  # A component whose key/0 raises during startup validation.
  def key, do: raise("fixture component key failure")
  def schema_version, do: 1
  def persistence, do: :durable
  def cast(data), do: {:ok, data}
  def upgrade(_, _), do: {:error, :not_versioned}
end

defmodule AlchemyCore.FixtureEntities.ContainerEntity do
  alias AlchemyCore.FixtureEntities.FixtureChild

  def container?, do: true
  def child_specs(%{test_pid: test_pid}), do: [{FixtureChild, test_pid}]
  def init(data), do: {:ok, data}

  def handle_event(%{type: :child_failed} = event, %{test_pid: test_pid} = state) do
    send(test_pid, {:child_failed, event})
    {:ok, :recorded, state}
  end

  def handle_event(%{payload: %{crash: reason}}, _state),
    do: raise("fixture crash: #{inspect(reason)}")

  def handle_event(_event, state), do: {:ok, :ok, state}
  def terminate(_reason, _state), do: :ok
end

defmodule AlchemyCore.FixtureEntities.InvalidContainerEntity do
  def container?, do: :invalid
  def init(data), do: {:ok, data}
  def handle_event(_event, state), do: {:ok, :ok, state}
  def terminate(_reason, _state), do: :ok
end

defmodule AlchemyCore.FixtureEntities.Probe do
  @moduledoc false

  @key {__MODULE__, :pid}

  def listen(pid) when is_pid(pid), do: :persistent_term.put(@key, pid)

  def clear do
    :persistent_term.erase(@key)
    :ok
  end

  def notify(message) do
    case :persistent_term.get(@key, nil) do
      pid when is_pid(pid) -> send(pid, message)
      _ -> :ok
    end
  end
end

defmodule AlchemyCore.FixtureEntities.DurableMutableEntity do
  alias Alchemy.Entity.Components

  def init(data), do: {:ok, data}

  def handle_event(%{payload: %{put: module, data: raw}}, %{components: components} = state) do
    case Components.put(components, module, raw) do
      {:ok, components} -> {:ok, :put, %{state | components: components}}
      {:error, reason} -> {:ok, {:error, reason}, state}
    end
  end

  def handle_event(%{payload: %{crash: reason}}, _state) do
    raise "fixture crash: #{inspect(reason)}"
  end

  def handle_event(%{payload: %{label: label}}, state), do: {:ok, label, state}
  def terminate(_reason, _state), do: :ok
end

defmodule AlchemyCore.FixtureEntities.DurableContainerEntity do
  alias AlchemyCore.FixtureEntities.Probe

  def container?, do: true
  def init(data), do: {:ok, data}

  def handle_event(%{type: :child_failed} = event, %{id: id} = state) do
    Probe.notify({:child_failed, id, event})
    {:ok, :recorded, state}
  end

  def handle_event(_event, state), do: {:ok, :ok, state}
  def terminate(_reason, _state), do: :ok
end

defmodule AlchemyCore.FixtureEntities.DurableRestartStormEntity do
  @moduledoc false

  # First init always succeeds. Later incarnations stop until the test calls
  # `allow_init/1` for that id (S9, after quarantine is about to be cleared).
  def allow_init(id) do
    :persistent_term.put(allow_key(id), true)
  end

  def clear_allow_init(id) do
    :persistent_term.erase(allow_key(id))
    :ok
  end

  def init(%{id: id} = data) do
    cond do
      :atomics.add_get(counter(id), 1, 1) == 1 ->
        {:ok, data}

      init_allowed?(id) ->
        {:ok, data}

      true ->
        {:stop, :storm}
    end
  end

  def handle_event(%{payload: %{crash: reason}}, _state) do
    raise "fixture crash: #{inspect(reason)}"
  end

  def handle_event(%{payload: %{label: label}}, state), do: {:ok, label, state}
  def terminate(_reason, _state), do: :ok

  defp allow_key(id), do: {__MODULE__, :allow_init, id}
  defp init_allowed?(id), do: :persistent_term.get(allow_key(id), false)

  defp counter(id) do
    key = {__MODULE__, id}

    case :persistent_term.get(key, nil) do
      ref when is_reference(ref) ->
        ref

      nil ->
        ref = :atomics.new(1, [])
        :persistent_term.put(key, ref)
        ref
    end
  end
end

defmodule AlchemyCore.FixtureEntities.BootFailingEntity do
  def init(_data), do: {:stop, :boot_failed}
  def handle_event(_event, state), do: {:ok, :ok, state}
  def terminate(_reason, _state), do: :ok
end

defmodule AlchemyCore.FixtureEntities.ReadyProbeEntity do
  alias AlchemyCore.FixtureEntities.Probe

  def init(%{id: id, parent: parent} = data) do
    ready =
      case parent do
        nil ->
          true

        parent_id ->
          Registry.lookup(AlchemyCore.Registry, {AlchemyCore.Entity, parent_id}) != []
      end

    Probe.notify({:ready_probe, id, parent, ready})
    {:ok, data}
  end

  def handle_event(_event, state), do: {:ok, :ok, state}
  def terminate(_reason, _state), do: :ok
end
