defmodule AlchemyCore.EntityHelpers do
  @moduledoc false

  alias AlchemyCore.EntitySupervisor

  def unique_id(prefix), do: {prefix, make_ref()}

  def attach!(id, module, data \\ nil, opts \\ []) do
    {:ok, branch} = apply(EntitySupervisor, :attach, [id, module, data, opts])

    ExUnit.Callbacks.on_exit(fn ->
      if Code.ensure_loaded?(EntitySupervisor) and
           function_exported?(EntitySupervisor, :detach, 1) do
        apply(EntitySupervisor, :detach, [id])
      end
    end)

    branch
  end

  def attach_telemetry(test_pid, entity_id) do
    handler_id = {__MODULE__, make_ref()}

    :ok =
      :telemetry.attach_many(
        handler_id,
        [[:alchemy, :entity, :failed], [:alchemy, :entity, :event, :dropped]],
        &__MODULE__.forward_telemetry/4,
        {test_pid, entity_id}
      )

    ExUnit.Callbacks.on_exit(fn -> :telemetry.detach(handler_id) end)
    handler_id
  end

  def forward_telemetry(event, measurements, %{entity_id: id} = metadata, {test_pid, id}) do
    send(test_pid, {:entity_telemetry, event, measurements, metadata})
  end

  def forward_telemetry(_event, _measurements, _metadata, _config), do: :ok

  def await_failure(id, timeout \\ 5_000) do
    receive do
      {:entity_telemetry, [:alchemy, :entity, :failed], measurements, %{entity_id: ^id} = meta} ->
        {measurements, meta}
    after
      timeout -> raise "timed out waiting for entity failure #{inspect(id)}"
    end
  end

  def await_running(id, timeout \\ 5_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_await_running(id, deadline)
  end

  defp do_await_running(id, deadline) do
    case apply(EntitySupervisor, :status, [id]) do
      :running ->
        :ok

      _ ->
        if System.monotonic_time(:millisecond) >= deadline do
          raise "entity #{inspect(id)} did not become running"
        end

        receive do
        after
          10 -> do_await_running(id, deadline)
        end
    end
  end

  def service_pids do
    [{_id, listener_pid, _type, _modules}] = Supervisor.which_children(AlchemyCore.TcpListener)

    %{
      root: Process.whereis(AlchemyCore.Supervisor),
      bus: Process.whereis(AlchemyCore.EventBus),
      scheduler: Process.whereis(AlchemyCore.TickScheduler),
      entities: Process.whereis(EntitySupervisor),
      tcp: Process.whereis(AlchemyCore.TcpListener),
      listener: listener_pid
    }
  end

  def event(id, label, extra \\ %{}) do
    %{
      type: :entity_fixture,
      schema_version: 1,
      source: {:system, :test},
      target: {:entity, id},
      payload: Map.put(extra, :label, label)
    }
  end

  def branch_children(branch), do: apply(AlchemyCore.Entity.Branch, :children, [branch])

  def child_pid(branch, child_id) do
    branch |> branch_children() |> Keyword.fetch!(child_id)
  end

  def contents_pid(branch), do: child_pid(branch, AlchemyCore.Entity.Contents)

  def contents_children(contents),
    do: apply(AlchemyCore.Entity.Contents, :children, [contents])

  def await_new_server(id, old_pid, timeout \\ 5_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_await_new_server(id, old_pid, deadline)
  end

  defp do_await_new_server(id, old_pid, deadline) do
    case apply(EntitySupervisor, :whereis, [id]) do
      pid when is_pid(pid) and pid != old_pid ->
        pid

      _ ->
        if System.monotonic_time(:millisecond) >= deadline do
          raise "entity #{inspect(id)} did not replace its server"
        end

        receive do
        after
          10 -> do_await_new_server(id, old_pid, deadline)
        end
    end
  end

  def attach_child_telemetry(test_pid, entity_id) do
    handler_id = {__MODULE__, :child, make_ref()}

    :ok =
      :telemetry.attach_many(
        handler_id,
        [[:alchemy, :entity, :child, :restarted], [:alchemy, :entity, :child, :gave_up]],
        &__MODULE__.forward_telemetry/4,
        {test_pid, entity_id}
      )

    ExUnit.Callbacks.on_exit(fn -> :telemetry.detach(handler_id) end)
    handler_id
  end
end
