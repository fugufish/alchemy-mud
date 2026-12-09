defmodule AlchemyCore.Entity.Loader do
  @moduledoc "Loads stored children under their current container Contents process."

  alias AlchemyCore.Entity.{Branch, Contents, Store}
  alias AlchemyCore.Entity.Store.Query
  alias AlchemyCore.EntitySupervisor
  alias AlchemyCore.PluginRegistry

  @registry AlchemyCore.Registry
  @wait_ms 5_000

  def trigger(container_id, opts \\ []) do
    case Registry.lookup(@registry, {Contents, container_id}) do
      [{contents, _}] ->
        ref = make_ref()
        send(contents, {:start_loader, self(), ref, opts})
        {:ok, ref}

      [] ->
        {:error, :not_found}
    end
  end

  @doc false
  def start_link(contents, container_id, opts) do
    pid = spawn_link(fn -> run(contents, container_id, opts) end)
    {:ok, pid}
  end

  defp run(contents, parent_id, opts) do
    {:ok, _} = Registry.register(@registry, {__MODULE__, contents}, nil)
    repo = Keyword.get(opts, :repo, Alchemy.Repo)
    registry = Keyword.get(opts, :registry, PluginRegistry.table_name())

    cap =
      Keyword.get(
        opts,
        :load_cap,
        Application.get_env(:alchemy_core, __MODULE__, [])[:load_cap] || 8
      )

    if not (is_integer(cap) and cap > 0), do: raise(ArgumentError, "invalid load_cap")

    case Query.children_of(repo, parent_id) do
      {:ok, ids} ->
        results =
          Task.async_stream(ids, &prepare(&1, parent_id, contents, repo, registry),
            max_concurrency: cap,
            timeout: :infinity
          )

        retries =
          ids
          |> Stream.zip(results)
          |> Enum.reduce([], fn
            {_id, {:ok, {:ok, id, registration, snapshot}}}, pending ->
              case attach(id, parent_id, contents, registration, snapshot, repo, registry) do
                :retry -> [id | pending]
                _ -> pending
              end

            {_id, {:ok, {:error, id, reason}}}, pending ->
              emit_failed(id, parent_id, reason)
              pending

            {id, {:exit, reason}}, pending ->
              emit_failed(id, parent_id, reason)
              pending

            _, pending ->
              pending
          end)

        # Retry loads after workers drain so they remain inside this container's cap.
        Enum.each(Enum.reverse(retries), &retry_attach(&1, parent_id, contents, repo, registry))

      {:error, reason} ->
        :logger.error("entity child scan failed: #{inspect(reason)}")
    end
  end

  defp prepare(id, parent_id, contents, repo, registry) do
    with :ok <- await_old_branch(id, contents),
         {:ok, row} <- preflight(repo, id),
         false <- row.quarantined_at != nil,
         {:ok, registration} <- resolve_type(registry, row) do
      case load_snapshot(repo, registry, id, parent_id) do
        {:ok, snapshot} -> {:ok, id, registration, snapshot}
        {:error, reason} -> {:error, id, reason}
      end
    else
      true ->
        :skip

      :already_attached ->
        :skip

      {:unknown_type, row} ->
        emit_unknown(id, parent_id, row)
        :skip

      {:error, reason} ->
        {:error, id, reason}
    end
  end

  defp preflight(repo, id) do
    case repo.query(
           "SELECT type, owner_plugin, quarantined_at::text FROM entities WHERE id = $1::text::uuid",
           [id]
         ) do
      {:ok, %{rows: [[type, owner, quarantine]]}} ->
        {:ok, %{type: type, owner_plugin: owner, quarantined_at: quarantine}}

      {:ok, %{rows: []}} ->
        {:error, :not_found}

      {:error, error} ->
        {:error, {:db, error}}
    end
  end

  defp resolve_type(registry, %{owner_plugin: owner, type: type} = row) do
    PluginRegistry.all(:entity_types, registry)
    |> Enum.find(fn %{key: {plugin, name}} ->
      Atom.to_string(plugin) == owner and Atom.to_string(name) == type
    end)
    |> case do
      nil -> {:unknown_type, row}
      registration -> {:ok, registration}
    end
  end

  defp load_snapshot(repo, registry, id, parent_id) do
    modules = Enum.map(PluginRegistry.all(:components, registry), & &1.module)
    meta = %{entity_id: id, parent_id: parent_id}
    :telemetry.execute([:alchemy, :entity, :loader, :prepare, :start], %{count: 1}, meta)

    try do
      Store.load(repo, id, modules)
    after
      :telemetry.execute([:alchemy, :entity, :loader, :prepare, :stop], %{count: 1}, meta)
    end
  end

  defp attach(id, parent_id, contents, registration, snapshot, repo, registry) do
    attach(id, parent_id, contents, registration, snapshot, repo, registry, 1)
  end

  defp attach(id, parent_id, contents, registration, snapshot, repo, registry, retries) do
    if owned?(contents, id) do
      :ok
    else
      case preflight(repo, id) do
        {:ok, %{quarantined_at: nil}} ->
          {max_restarts, max_seconds} = registration.metadata.restart

          opts = [
            parent: parent_id,
            durable: true,
            repo: repo,
            registry: registry,
            origin: :stored,
            snapshot: snapshot,
            container: registration.metadata.container,
            max_restarts: max_restarts,
            max_seconds: max_seconds
          ]

          data = %{
            id: id,
            type: registration.key,
            components: snapshot.components,
            parent: parent_id
          }

          case EntitySupervisor.attach(id, registration.module, data, opts) do
            {:ok, _} ->
              :ok

            {:error, {:already_attached, ^id}} ->
              if owned?(contents, id) do
                :ok
              else
                case await_old_branch(id, contents) do
                  :already_attached ->
                    :ok

                  :ok when retries > 0 ->
                    :retry

                  :ok ->
                    emit_failed(id, parent_id, :already_attached)

                  {:error, reason} ->
                    emit_failed(id, parent_id, reason)
                end
              end

            {:error, reason} ->
              emit_failed(id, parent_id, reason)
          end

        {:ok, _} ->
          :ok

        {:error, reason} ->
          emit_failed(id, parent_id, reason)
      end
    end
  end

  defp retry_attach(id, parent_id, contents, repo, registry) do
    with :ok <- await_old_branch(id, contents),
         {:ok, row} <- preflight(repo, id),
         false <- row.quarantined_at != nil,
         {:ok, registration} <- resolve_type(registry, row),
         {:ok, snapshot} <- load_snapshot(repo, registry, id, parent_id) do
      attach(id, parent_id, contents, registration, snapshot, repo, registry, 0)
    else
      true -> :ok
      :already_attached -> :ok
      {:unknown_type, row} -> emit_unknown(id, parent_id, row)
      {:error, reason} -> emit_failed(id, parent_id, reason)
    end
  end

  defp await_old_branch(id, contents) do
    await_old_branch(id, contents, System.monotonic_time(:millisecond) + @wait_ms)
  end

  defp await_old_branch(id, contents, deadline) do
    case Registry.lookup(@registry, {Branch, id}) do
      [{pid, _}] ->
        if owned?(contents, id) do
          :already_attached
        else
          ref = Process.monitor(pid)
          remaining = max(deadline - System.monotonic_time(:millisecond), 0)

          receive do
            {:DOWN, ^ref, :process, ^pid, _} -> await_old_branch(id, contents, deadline)
          after
            remaining ->
              Process.demonitor(ref, [:flush])

              case Registry.lookup(@registry, {Branch, id}) do
                [] ->
                  :ok

                _ ->
                  if owned?(contents, id),
                    do: :already_attached,
                    else: {:error, :old_branch_timeout}
              end
          end
        end

      [] ->
        :ok
    end
  end

  defp owned?(contents, id) do
    ref = Process.monitor(contents)

    try do
      GenServer.call(contents, :children, :infinity)
      |> Enum.any?(fn {child_id, pid} -> child_id == id and Process.alive?(pid) end)
    catch
      :exit, _ -> false
    after
      Process.demonitor(ref, [:flush])
    end
  end

  defp emit_failed(id, parent_id, reason) do
    :telemetry.execute([:alchemy, :entity, :load_failed], %{count: 1}, %{
      entity_id: id,
      parent_id: parent_id,
      reason: reason
    })
  end

  defp emit_unknown(id, parent_id, row) do
    :telemetry.execute([:alchemy, :entity, :unknown_type], %{count: 1}, %{
      entity_id: id,
      parent_id: parent_id,
      owner_plugin: row.owner_plugin,
      type: row.type
    })
  end
end
