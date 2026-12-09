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

  @lifecycle_events [
    [:alchemy, :entity, :unknown_type],
    [:alchemy, :entity, :load_failed],
    [:alchemy, :entity, :loader, :prepare, :start],
    [:alchemy, :entity, :loader, :prepare, :stop],
    [:alchemy, :entity, :world, :offline],
    [:alchemy, :entity, :quarantine, :set],
    [:alchemy, :entity, :quarantine, :cleared]
  ]

  @doc """
  Shared SQL sandbox owner, lifecycle registry, and the durable config keys.

  `on_exit` detaches registered later run first, then this owner stops.
  """
  def setup_lifecycle! do
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(Alchemy.Repo, shared: true)

    ExUnit.Callbacks.on_exit(fn ->
      if Process.alive?(owner), do: Ecto.Adapters.SQL.Sandbox.stop_owner(owner)
    end)

    put_config(AlchemyCore.Entity.Server, flush_interval_ms: 5_000)
    put_config(AlchemyCore.Entity.Loader, load_cap: 8)
    put_config(AlchemyCore.Entity.BootLoader, world_id: nil)

    AlchemyCore.FixtureEntities.Probe.listen(self())
    ExUnit.Callbacks.on_exit(fn -> AlchemyCore.FixtureEntities.Probe.clear() end)

    registry = lifecycle_registry!()
    %{registry: registry, repo: Alchemy.Repo, opts: [registry: registry, repo: Alchemy.Repo]}
  end

  def put_config(key, overrides) do
    previous = Application.get_env(:alchemy_core, key)
    merged = Keyword.merge(previous || [], overrides)
    Application.put_env(:alchemy_core, key, merged)

    ExUnit.Callbacks.on_exit(fn ->
      if previous == nil do
        Application.delete_env(:alchemy_core, key)
      else
        Application.put_env(:alchemy_core, key, previous)
      end
    end)

    merged
  end

  def lifecycle_registry! do
    alias AlchemyCore.TestFixtures, as: Fixtures

    Fixtures.load([:entity_lifecycle])

    snapshot =
      case apply(AlchemyCore.PluginLoader, :load, [[Fixtures.app(:entity_lifecycle)]]) do
        {:ok, snapshot} -> snapshot
        {:error, reason} -> raise "lifecycle fixture failed to load: #{inspect(reason)}"
      end

    table = :"t47_lifecycle_#{System.unique_integer([:positive])}"
    :ets.new(table, [:named_table, :set, :public])

    for registration <- snapshot.registrations do
      true = :ets.insert(table, {{registration.type, registration.key}, registration})
    end

    table
  end

  def spawn_registered(type_key, parent, components, opts) do
    result = apply(Alchemy.Entity.Spawn, :spawn, [type_key, parent, components, opts])

    with {:ok, id} <- result do
      detach_later(id)
    end

    result
  end

  def detach_later(id) do
    ExUnit.Callbacks.on_exit(fn ->
      if apply(EntitySupervisor, :status, [id]) != :not_found do
        apply(EntitySupervisor, :detach, [id])
      end
    end)

    :ok
  end

  def insert_entity!(attrs) do
    case apply(AlchemyCore.Entity.Store, :insert, [Alchemy.Repo, attrs]) do
      {:ok, snapshot} -> snapshot
      {:error, reason} -> raise "entity insert failed: #{inspect(reason)}"
    end
  end

  def stored_entity!(type_name, parent_id) when is_atom(type_name) do
    insert_entity!(%{
      type: Atom.to_string(type_name),
      owner_plugin: "entity_lifecycle",
      parent_id: parent_id
    })
  end

  def insert_component!(entity_id, key, schema_version, json) when is_binary(json) do
    updated_at = DateTime.utc_now() |> DateTime.to_iso8601()

    Alchemy.Repo.query!(
      """
      INSERT INTO entity_components
        (entity_id, key, schema_version, data, updated_at)
      VALUES ($1::text::uuid, $2, $3, $4::text::jsonb, $5::text::timestamptz)
      """,
      [entity_id, key, schema_version, json, updated_at]
    )
  end

  def component_json(entity_id, key) do
    %{rows: rows} =
      Alchemy.Repo.query!(
        """
        SELECT data::text FROM entity_components
        WHERE entity_id = $1::text::uuid AND key = $2
        """,
        [entity_id, key]
      )

    case rows do
      [] -> nil
      [[text]] -> JSON.decode!(text)
    end
  end

  def lock_version!(entity_id) do
    %{rows: [[version]]} =
      Alchemy.Repo.query!(
        "SELECT lock_version FROM entities WHERE id = $1::text::uuid",
        [entity_id]
      )

    version
  end

  def load_snapshot!(id, modules) do
    case apply(AlchemyCore.Entity.Store, :load, [Alchemy.Repo, id, modules]) do
      {:ok, snapshot} -> snapshot
      other -> raise "expected Store.load/3 to succeed for #{id}, got #{inspect(other)}"
    end
  end

  def live_components(id) do
    pid = apply(EntitySupervisor, :whereis, [id])

    unless is_pid(pid) do
      raise "entity #{inspect(id)} has no ready server"
    end

    :sys.get_state(pid).entity_state.components
  end

  def component_state(id) do
    apply(Alchemy.Entity.Components, :state, [live_components(id)])
  end

  def flush(server), do: apply(AlchemyCore.Entity.Server, :flush, [server])

  def dirty(server), do: apply(AlchemyCore.Entity.Server, :dirty, [server])

  def pause_flush(server), do: apply(AlchemyCore.Entity.Server, :pause_flush, [server])

  def dispatch_and_save(server, event) do
    apply(AlchemyCore.Entity.Server, :dispatch_and_save, [server, event])
  end

  def loader_trigger(container_id, opts \\ []) do
    apply(AlchemyCore.Entity.Loader, :trigger, [container_id, opts])
  end

  def boot_load(world_id, opts \\ []) do
    apply(AlchemyCore.Entity.BootLoader, :load, [world_id, opts])
  end

  def boot_start(opts) do
    apply(AlchemyCore.Entity.BootLoader, :start_link, [opts])
  end

  def quarantine_clear(id, opts \\ []) do
    apply(AlchemyCore.Entity.Quarantine, :clear, [id, opts])
  end

  def attach_lifecycle_telemetry(test_pid \\ self()) do
    handler_id = {__MODULE__, :lifecycle, make_ref()}

    :ok =
      :telemetry.attach_many(
        handler_id,
        @lifecycle_events,
        &__MODULE__.forward_any/4,
        test_pid
      )

    ExUnit.Callbacks.on_exit(fn -> :telemetry.detach(handler_id) end)
    handler_id
  end

  def forward_any(event, measurements, metadata, test_pid) do
    send(test_pid, {:entity_telemetry, event, measurements, metadata})
  end

  def await_telemetry(event, timeout \\ 5_000) do
    receive do
      {:entity_telemetry, ^event, measurements, metadata} ->
        {measurements, metadata}
    after
      timeout ->
        raise "timed out waiting for #{inspect(event)}"
    end
  end

  def await_loader_started(ref, timeout \\ 5_000) do
    receive do
      {:loader_started, ^ref, pid} when is_pid(pid) ->
        {:ok, pid}

      {:loader_error, ^ref, reason} ->
        {:error, reason}
    after
      timeout ->
        raise "timed out waiting for loader ref #{inspect(ref)}"
    end
  end

  @doc """
  Triggers a loader pass and waits until that pass has finished.

  The pid from `{:loader_started, ref, pid}` is monitored to completion. Exit
  `:normal` or `:shutdown` is success, then `child_ids` must be running. Any
  other observed reason fails the wait. A still-running pid is not completion.

  A fast pass can exit before `Process.monitor/1`. The monitor then reports
  `:noproc` and the real reason is gone. `:noproc` is success only when
  `child_ids` are running and the Contents pid is unchanged. The loader is
  linked to Contents, so a crashed pass restarts Contents and that pid changes.
  """
  def await_loader_pass(container_id, opts, child_ids, timeout \\ 5_000) do
    contents_before = live_contents(container_id)

    case loader_trigger(container_id, opts) do
      {:ok, ref} ->
        case await_loader_started(ref, timeout) do
          {:ok, pid} ->
            mon = Process.monitor(pid)

            try do
              case await_loader_down(mon, pid, timeout) do
                reason when reason in [:normal, :shutdown] ->
                  Enum.each(child_ids, &await_running(&1, timeout))

                :noproc ->
                  accept_finished_pass!(container_id, contents_before, child_ids, timeout)

                :timeout ->
                  raise "loader pass did not finish for #{inspect(container_id)}"

                reason ->
                  raise "loader exited during the pass: #{inspect(reason)}"
              end
            after
              Process.demonitor(mon, [:flush])
            end

          {:error, reason} ->
            raise "loader failed to start: #{inspect(reason)}"
        end

      other ->
        raise "Loader.trigger/2 failed: #{inspect(other)}"
    end
  end

  defp await_loader_down(mon, pid, timeout) do
    receive do
      {:DOWN, ^mon, :process, ^pid, reason} ->
        reason
    after
      timeout ->
        :timeout
    end
  end

  # `:noproc` has no exit reason. Require the settled child set and the same
  # Contents process so a linked crash is not mistaken for a finished pass.
  defp accept_finished_pass!(container_id, contents_before, child_ids, timeout) do
    contents_now = live_contents(container_id)

    cond do
      not is_pid(contents_before) or contents_now != contents_before ->
        raise "loader pass crashed for #{inspect(container_id)}: Contents changed from #{inspect(contents_before)} to #{inspect(contents_now)}"

      true ->
        Enum.each(child_ids, &await_running(&1, timeout))
    end
  end

  defp live_contents(id) do
    case branch_pid(id) do
      branch when is_pid(branch) ->
        branch |> branch_children() |> Keyword.get(AlchemyCore.Entity.Contents)

      _ ->
        nil
    end
  end

  def server_pid(id), do: apply(EntitySupervisor, :whereis, [id])

  def branch_pid(id) do
    case Registry.lookup(AlchemyCore.Registry, {AlchemyCore.Entity.Branch, id}) do
      [{pid, _meta}] -> pid
      [] -> nil
    end
  end

  def root_branch_pids do
    for {_id, pid, _type, _modules} <- DynamicSupervisor.which_children(EntitySupervisor),
        is_pid(pid),
        do: pid
  end
end
