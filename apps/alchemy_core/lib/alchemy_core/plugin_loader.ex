defmodule AlchemyCore.PluginLoader.Error do
  @moduledoc """
  Failure while resolving the configured plugin list.

  `plugins` names the plugin IDs involved, or the application atom when no
  manifest ID exists. `key` is the conflicting registry key for a duplicate
  `{type, key}`, the shared `exclusive` term for a duplicate exclusive event
  handler, the registration key for an invalid event handler, and `nil`
  otherwise. `reason` is a tagged cause. The message names the plugins, the
  key, and the contract versions when those are part of the failure.
  """

  @type t :: %__MODULE__{
          reason: term(),
          plugins: [atom()],
          key: term()
        }

  defexception [:reason, :plugins, :key]

  @impl Exception
  def message(%__MODULE__{reason: {:missing_app, _detail}, plugins: [app]}) do
    "application #{inspect(app)} has no .app file and cannot be loaded"
  end

  def message(%__MODULE__{reason: :missing_manifest, plugins: plugins}) do
    "#{named(plugins)} does not set :plugin_manifest"
  end

  def message(%__MODULE__{reason: {:missing_manifest_module, module, _reason}, plugins: plugins}) do
    "#{named(plugins)} manifest module #{inspect(module)} could not be loaded"
  end

  def message(%__MODULE__{reason: {:missing_manifest_callback, module}, plugins: plugins}) do
    "#{named(plugins)} manifest module #{inspect(module)} does not export manifest/0"
  end

  def message(%__MODULE__{reason: {:manifest_callback, detail}, plugins: plugins}) do
    "#{named(plugins)} failed while calling manifest/0: #{detail}"
  end

  def message(%__MODULE__{reason: {:malformed_manifest, _kind}, plugins: plugins}) do
    "#{named(plugins)} returned a malformed manifest"
  end

  def message(%__MODULE__{reason: {:malformed_registration, _kind}, plugins: plugins}) do
    "#{named(plugins)} has a malformed registration"
  end

  def message(%__MODULE__{reason: {:invalid_registration_type, type}, plugins: plugins}) do
    "#{named(plugins)} registration type #{inspect(type)} is not a supported registry type"
  end

  def message(%__MODULE__{reason: {:owner_mismatch, owner}, plugins: plugins}) do
    "#{named(plugins)} registration owner #{inspect(owner)} does not match the manifest id"
  end

  def message(%__MODULE__{
        reason: {:contract_version, plugin_version, declared, expected},
        plugins: plugins
      })
      when is_binary(plugin_version) do
    "#{named(plugins)} version #{plugin_version} declares contract version #{declared}, " <>
      "which does not equal core contract version #{expected}"
  end

  def message(%__MODULE__{reason: {:contract_version, declared, expected}, plugins: plugins}) do
    "#{named(plugins)} declares contract version #{declared}, " <>
      "which does not equal core contract version #{expected}"
  end

  def message(%__MODULE__{reason: {:duplicate_id, apps}, plugins: [id]}) do
    "duplicate plugin id #{inspect(id)} declared by #{human_list(apps)}"
  end

  def message(%__MODULE__{reason: :missing_dependency, plugins: [plugin | missing]}) do
    "plugin #{inspect(plugin)} requires #{human_list(missing)}, which is not configured"
  end

  def message(%__MODULE__{reason: :cycle, plugins: plugins}) do
    "dependency cycle among #{human_list(plugins)}"
  end

  def message(%__MODULE__{reason: {:duplicate_key, type}, plugins: [owner, owner], key: key}) do
    "plugin #{inspect(owner)} registers #{inspect(type)} key #{inspect(key)} more than once"
  end

  def message(%__MODULE__{reason: {:duplicate_key, type}, plugins: plugins, key: key}) do
    "#{named(plugins)} register duplicate #{inspect(type)} key #{inspect(key)}"
  end

  def message(%__MODULE__{
        reason: {:duplicate_exclusive_key, type},
        plugins: [owner, owner],
        key: key
      }) do
    "plugin #{inspect(owner)} declares exclusive #{inspect(type)} key #{inspect(key)} more than once"
  end

  def message(%__MODULE__{reason: {:duplicate_exclusive_key, type}, plugins: plugins, key: key}) do
    "#{named(plugins)} declare the same exclusive #{inspect(type)} key #{inspect(key)}"
  end

  def message(%__MODULE__{reason: {:invalid_event_handler, detail}, plugins: plugins, key: key}) do
    "#{named(plugins)} has an invalid event handler #{inspect(key)}: #{inspect(detail)}"
  end

  def message(%__MODULE__{
        reason: {:invalid_scheduled_system, detail},
        plugins: plugins,
        key: key
      }) do
    "#{named(plugins)} has an invalid scheduled system #{inspect(key)}: #{inspect(detail)}"
  end

  def message(%__MODULE__{reason: {:invalid_child_spec, {:duplicate_id, id}}, plugins: plugins}) do
    "#{named(plugins)} declares duplicate child id #{inspect(id)}"
  end

  def message(%__MODULE__{reason: {:invalid_child_spec, detail}, plugins: plugins}) do
    "#{named(plugins)} has an invalid child spec: #{child_spec_detail(detail)}"
  end

  def message(%__MODULE__{reason: reason, plugins: plugins, key: key}) do
    "plugin load failed for #{named(plugins)} (#{inspect(reason)}, key: #{inspect(key)})"
  end

  defp named([plugin]), do: "plugin #{inspect(plugin)}"

  defp named(plugins) when is_list(plugins), do: "plugins #{human_list(plugins)}"

  defp child_spec_detail(detail) when is_binary(detail), do: detail
  defp child_spec_detail(detail), do: inspect(detail)

  defp human_list([one]), do: inspect(one)

  defp human_list([first, second]), do: "#{inspect(first)} and #{inspect(second)}"

  defp human_list(items) do
    {leading, [last]} = Enum.split(items, -1)
    Enum.map_join(leading, ", ", &inspect/1) <> ", and " <> inspect(last)
  end
end

defmodule AlchemyCore.PluginLoader do
  @moduledoc """
  Loads an explicit list of plugin applications into an ordered snapshot.

  Each entry is an OTP application atom. `load/1` calls `Application.load/1`
  for that atom, treats `{:error, {:already_loaded, _}}` as success, and
  reads `:plugin_manifest` only from those applications. The named module's
  `manifest/0` callback supplies an `Alchemy.Plugin.Manifest`.

  The loader rejects a missing `.app`, a missing or malformed manifest,
  duplicate plugin IDs, an unconfigured required ID, a dependency cycle, a
  contract version other than `Alchemy.Plugin.contract_version/0`, a
  duplicate `{registry type, key}`, an `:event_handlers` registration that
  `AlchemyCore.EventBus.Subscription.validate_registration/1` rejects, two
  `:event_handlers` registrations that share a non-nil `exclusive` term, a
  `:scheduled_systems` registration whose metadata or module
  `AlchemyCore.TickScheduler.SystemSubscription.validate_registration/1`
  rejects or whose synthetic bus id `{:plugin, owner, {:scheduled_system,
  key}}` equals an `:event_handlers` id (`{:invalid_scheduled_system,
  detail}`), a
  child spec that `Supervisor.child_spec/2` rejects, a child id repeated inside one plugin,
  and a normalized spec list that `:supervisor.check_childspecs/1` rejects.
  Dependency order is Kahn's algorithm.
  When several plugins are ready together, the earlier configured application
  is emitted first.

  `load/1` does not write the registry, start workers, call
  `Application.ensure_all_started/1`, or scan loaded applications and modules.
  """

  alias Alchemy.Plugin
  alias Alchemy.Plugin.Manifest
  alias Alchemy.Plugin.Registration
  alias AlchemyCore.EventBus.Subscription
  alias AlchemyCore.PluginLoader.Error
  alias AlchemyCore.TickScheduler.SystemSubscription

  @type child_plan :: %{id: atom(), specs: [Supervisor.child_spec()]}

  @type snapshot :: %{
          ids: [atom()],
          registrations: [Registration.t()],
          children: [child_plan()]
        }

  @doc """
  Validates `apps` and returns dependency-ordered plugin IDs, registrations,
  and per-plugin child specs.

  `children` keeps each plugin ID (`%{id: plugin_id, specs: child_specs}`) in
  the same order as `ids`, including plugins whose spec list is empty.
  Each spec has been normalized with `Supervisor.child_spec/2`.
  """
  @spec load([atom()]) :: {:ok, snapshot()} | {:error, Error.t()}
  def load(apps) when is_list(apps) do
    with {:ok, manifests} <- fetch_manifests(apps),
         :ok <- reject_duplicate_ids(manifests),
         :ok <- reject_missing_requirements(manifests),
         {:ok, ordered} <- order_manifests(manifests),
         :ok <- reject_duplicate_keys(ordered),
         :ok <- reject_scheduled_id_collisions(ordered),
         :ok <- reject_duplicate_exclusive_keys(ordered),
         {:ok, children} <- normalize_children(ordered) do
      {:ok, snapshot(ordered, children)}
    end
  end

  defp fetch_manifests(apps) do
    apps
    |> Enum.reduce_while({:ok, []}, fn app, {:ok, acc} ->
      case fetch_manifest(app) do
        {:ok, manifest} -> {:cont, {:ok, [{app, manifest} | acc]}}
        {:error, _error} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, loaded} -> {:ok, Enum.reverse(loaded)}
      {:error, _error} = error -> error
    end
  end

  defp fetch_manifest(app) do
    with :ok <- load_application(app),
         {:ok, module} <- manifest_module(app),
         {:ok, raw} <- invoke_manifest(app, module) do
      normalize_manifest(app, raw)
    end
  end

  defp load_application(app) do
    case Application.load(app) do
      :ok ->
        :ok

      {:error, {:already_loaded, _app}} ->
        :ok

      {:error, reason} ->
        {:error, error({:missing_app, load_reason(reason)}, [app], nil)}
    end
  end

  defp load_reason({message, _file})
       when message in [~c"no such file or directory", "no such file or directory"],
       do: :enoent

  defp load_reason(reason), do: reason

  defp manifest_module(app) do
    case Application.fetch_env(app, :plugin_manifest) do
      {:ok, module} when is_atom(module) and not is_nil(module) ->
        {:ok, module}

      _missing ->
        {:error, error(:missing_manifest, [app], nil)}
    end
  end

  defp invoke_manifest(app, module) do
    with :ok <- ensure_manifest_callback(app, module) do
      try do
        {:ok, module.manifest()}
      rescue
        exception ->
          {:error, error({:manifest_callback, Exception.message(exception)}, [app], nil)}
      end
    end
  end

  # The callback is manifest/0. Do not require a behaviour attribute.
  defp ensure_manifest_callback(app, module) do
    case Code.ensure_loaded(module) do
      {:module, ^module} ->
        if function_exported?(module, :manifest, 0) do
          :ok
        else
          {:error, error({:missing_manifest_callback, module}, [app], nil)}
        end

      {:error, reason} ->
        {:error, error({:missing_manifest_module, module, reason}, [app], nil)}
    end
  end

  defp normalize_manifest(app, %Manifest{} = manifest) do
    expected = Plugin.contract_version()

    cond do
      not valid_fields?(manifest) ->
        {:error, error({:malformed_manifest, :fields}, [label(app, manifest)], nil)}

      manifest.contract_version != expected ->
        {:error,
         error(
           {:contract_version, manifest.version, manifest.contract_version, expected},
           [manifest.id],
           nil
         )}

      true ->
        validate_registrations(manifest, expected)
    end
  end

  defp normalize_manifest(app, other) do
    {:error, error({:malformed_manifest, :struct}, [label(app, other)], nil)}
  end

  defp valid_fields?(%Manifest{} = manifest) do
    valid_id?(manifest.id) and is_binary(manifest.version) and valid_requires?(manifest.requires) and
      valid_version?(manifest.contract_version) and proper_list?(manifest.registrations) and
      proper_list?(manifest.children)
  end

  # is_list/1 is true for improper lists. Reject those before Enum walks them.
  defp valid_requires?(requires) do
    proper_list?(requires) and Enum.all?(requires, &valid_id?/1)
  end

  defp proper_list?([]), do: true
  defp proper_list?([_head | tail]), do: proper_list?(tail)
  defp proper_list?(_term), do: false

  defp valid_version?(version), do: is_integer(version) and version > 0

  defp valid_id?(id), do: is_atom(id) and not is_nil(id)

  defp validate_registrations(%Manifest{} = manifest, expected) do
    manifest.registrations
    |> Enum.reduce_while(:ok, fn registration, :ok ->
      case validate_registration(manifest, registration, expected) do
        :ok -> {:cont, :ok}
        {:error, _error} = error -> {:halt, error}
      end
    end)
    |> case do
      :ok -> {:ok, manifest}
      {:error, _error} = error -> error
    end
  end

  defp validate_registration(manifest, %Registration{} = registration, expected) do
    cond do
      registration.type not in Registration.types() ->
        {:error, error({:invalid_registration_type, registration.type}, [manifest.id], nil)}

      not valid_id?(registration.owner) or registration.owner != manifest.id ->
        {:error,
         error(
           {:owner_mismatch, registration.owner},
           owner_plugins(manifest.id, registration.owner),
           nil
         )}

      not valid_id?(registration.module) ->
        {:error, error({:malformed_registration, :module}, [manifest.id], nil)}

      not valid_version?(registration.contract_version) ->
        {:error, error({:malformed_registration, :contract_version}, [manifest.id], nil)}

      registration.contract_version != expected ->
        {:error,
         error({:contract_version, registration.contract_version, expected}, [manifest.id], nil)}

      registration.type == :event_handlers ->
        validate_event_handler(manifest, registration)

      registration.type == :scheduled_systems ->
        validate_scheduled_system(manifest, registration)

      true ->
        :ok
    end
  end

  defp validate_registration(manifest, _other, _expected) do
    {:error, error({:malformed_registration, :struct}, [manifest.id], nil)}
  end

  defp validate_event_handler(manifest, registration) do
    case Subscription.validate_registration(registration) do
      :ok ->
        :ok

      {:error, detail} ->
        {:error, error({:invalid_event_handler, detail}, [manifest.id], registration.key)}
    end
  end

  defp validate_scheduled_system(manifest, registration) do
    case SystemSubscription.validate_registration(registration) do
      :ok ->
        :ok

      {:error, detail} ->
        {:error, error({:invalid_scheduled_system, detail}, [manifest.id], registration.key)}
    end
  end

  defp owner_plugins(id, owner) when is_atom(owner) and not is_nil(owner) and owner != id,
    do: [id, owner]

  defp owner_plugins(id, _owner), do: [id]

  defp label(_app, %Manifest{id: id}) when is_atom(id) and not is_nil(id), do: id
  defp label(_app, %{id: id}) when is_atom(id) and not is_nil(id), do: id
  defp label(app, _other), do: app

  defp reject_duplicate_ids(loaded) do
    loaded
    |> Enum.reduce_while(%{}, fn {app, manifest}, seen ->
      case Map.fetch(seen, manifest.id) do
        :error ->
          {:cont, Map.put(seen, manifest.id, app)}

        {:ok, first_app} ->
          {:halt, {:error, error({:duplicate_id, [first_app, app]}, [manifest.id], nil)}}
      end
    end)
    |> case do
      {:error, _error} = error -> error
      _seen -> :ok
    end
  end

  defp reject_missing_requirements(loaded) do
    ids = MapSet.new(loaded, fn {_app, manifest} -> manifest.id end)

    Enum.reduce_while(loaded, :ok, fn {_app, manifest}, :ok ->
      case manifest.requires |> Enum.reject(&MapSet.member?(ids, &1)) |> Enum.uniq() do
        [] ->
          {:cont, :ok}

        missing ->
          {:halt, {:error, error(:missing_dependency, [manifest.id | missing], nil)}}
      end
    end)
  end

  defp order_manifests(loaded) do
    by_id = Map.new(loaded, fn {_app, manifest} -> {manifest.id, manifest} end)
    apps_by_id = Map.new(loaded, fn {app, manifest} -> {manifest.id, app} end)

    index =
      loaded
      |> Enum.with_index()
      |> Map.new(fn {{_app, manifest}, position} -> {manifest.id, position} end)

    {outgoing, indegree} = dependency_graph(loaded)

    ready =
      indegree
      |> Enum.filter(fn {_id, degree} -> degree == 0 end)
      |> Enum.map(fn {id, _degree} -> id end)
      |> Enum.sort_by(&Map.fetch!(index, &1))

    case kahn(ready, outgoing, indegree, index, []) do
      {:ok, ids} ->
        {:ok, Enum.map(ids, fn id -> {Map.fetch!(apps_by_id, id), Map.fetch!(by_id, id)} end)}

      {:error, remaining} ->
        {:error, error(:cycle, cycle_members(remaining, by_id, index), nil)}
    end
  end

  defp dependency_graph(loaded) do
    ids = Enum.map(loaded, fn {_app, manifest} -> manifest.id end)
    outgoing = Map.new(ids, &{&1, []})
    indegree = Map.new(ids, &{&1, 0})

    Enum.reduce(loaded, {outgoing, indegree}, fn {_app, manifest}, graph ->
      Enum.reduce(Enum.uniq(manifest.requires), graph, fn requirement, {outgoing, indegree} ->
        {
          Map.update!(outgoing, requirement, &[manifest.id | &1]),
          Map.update!(indegree, manifest.id, &(&1 + 1))
        }
      end)
    end)
  end

  # Ready plugins are kept in configured order. That is the tie-break when
  # several plugins have no unfinished requirements.
  defp kahn([], _outgoing, indegree, _index, acc) do
    case for {id, degree} <- indegree, degree > 0, do: id do
      [] -> {:ok, Enum.reverse(acc)}
      remaining -> {:error, remaining}
    end
  end

  defp kahn([id | ready], outgoing, indegree, index, acc) do
    {indegree, unlocked} =
      Enum.reduce(Map.fetch!(outgoing, id), {indegree, []}, fn dependent, {indegree, unlocked} ->
        degree = Map.fetch!(indegree, dependent) - 1
        indegree = Map.put(indegree, dependent, degree)

        if degree == 0 do
          {indegree, [dependent | unlocked]}
        else
          {indegree, unlocked}
        end
      end)

    ready = Enum.sort_by(ready ++ unlocked, &Map.fetch!(index, &1))
    kahn(ready, outgoing, indegree, index, [id | acc])
  end

  defp cycle_members(remaining, by_id, index) do
    remaining_set = MapSet.new(remaining)

    graph =
      Map.new(remaining, fn id ->
        %Manifest{requires: requires} = Map.fetch!(by_id, id)

        filtered =
          requires
          |> Enum.filter(&MapSet.member?(remaining_set, &1))
          |> Enum.uniq()

        {id, filtered}
      end)

    members =
      remaining
      |> Enum.filter(&reaches_self?(&1, graph))
      |> Enum.sort_by(&Map.fetch!(index, &1))

    case members do
      [] -> Enum.sort_by(remaining, &Map.fetch!(index, &1))
      members -> members
    end
  end

  defp reaches_self?(start, graph) do
    graph |> Map.fetch!(start) |> dfs_reaches(start, graph, MapSet.new())
  end

  defp dfs_reaches([], _start, _graph, _visited), do: false

  defp dfs_reaches([node | rest], start, graph, visited) do
    cond do
      node == start ->
        true

      MapSet.member?(visited, node) ->
        dfs_reaches(rest, start, graph, visited)

      true ->
        neighbors = Map.fetch!(graph, node)
        dfs_reaches(neighbors ++ rest, start, graph, MapSet.put(visited, node))
    end
  end

  defp reject_duplicate_keys(ordered) do
    registrations = Enum.flat_map(ordered, fn {_app, manifest} -> manifest.registrations end)

    case first_duplicate_key(registrations) do
      nil ->
        :ok

      {type, key, owners} ->
        {:error, error({:duplicate_key, type}, owners, key)}
    end
  end

  defp first_duplicate_key(registrations) do
    registrations
    |> Enum.reduce_while(%{}, fn registration, seen ->
      token = {registration.type, registration.key}

      case Map.fetch(seen, token) do
        :error ->
          {:cont, Map.put(seen, token, registration.owner)}

        {:ok, owner} ->
          {:halt, {registration.type, registration.key, [owner, registration.owner]}}
      end
    end)
    |> case do
      {type, key, owners} -> {type, key, owners}
      _seen -> nil
    end
  end

  # A scheduled system's synthetic bus subscription must not take an
  # ordinary event handler's id.
  defp reject_scheduled_id_collisions(ordered) do
    registrations = Enum.flat_map(ordered, fn {_app, manifest} -> manifest.registrations end)

    handler_ids =
      for %Registration{type: :event_handlers, owner: owner, key: key} <- registrations,
          into: MapSet.new(),
          do: {:plugin, owner, key}

    Enum.find_value(registrations, :ok, fn
      %Registration{type: :scheduled_systems, owner: owner, key: key} ->
        bus_id = SystemSubscription.plugin_bus_id(owner, key)

        if MapSet.member?(handler_ids, bus_id),
          do: {:error, error({:invalid_scheduled_system, {:id_collision, bus_id}}, [owner], key)}

      _other ->
        nil
    end)
  end

  # Validation has already accepted every :event_handlers metadata map.
  defp reject_duplicate_exclusive_keys(ordered) do
    ordered
    |> Enum.flat_map(fn {_app, manifest} -> manifest.registrations end)
    |> Enum.filter(&(&1.type == :event_handlers))
    |> Enum.reduce_while(%{}, fn registration, seen ->
      case Map.get(registration.metadata, :exclusive) do
        nil ->
          {:cont, seen}

        exclusive ->
          case Map.fetch(seen, exclusive) do
            :error ->
              {:cont, Map.put(seen, exclusive, registration.owner)}

            {:ok, owner} ->
              owners = Enum.sort([owner, registration.owner])

              {:halt,
               {:error, error({:duplicate_exclusive_key, :event_handlers}, owners, exclusive)}}
          end
      end
    end)
    |> case do
      {:error, _error} = error -> error
      _seen -> :ok
    end
  end

  defp normalize_children(ordered) do
    ordered
    |> Enum.reduce_while([], fn {_app, manifest}, plans ->
      case normalize_plugin_children(manifest) do
        {:ok, specs} -> {:cont, [%{id: manifest.id, specs: specs} | plans]}
        {:error, _error} = error -> {:halt, error}
      end
    end)
    |> case do
      {:error, _error} = error -> error
      plans -> {:ok, Enum.reverse(plans)}
    end
  end

  defp normalize_plugin_children(%Manifest{id: plugin_id, children: children}) do
    children
    |> Enum.reduce_while({[], MapSet.new()}, fn child, {specs, ids} ->
      case normalize_child(plugin_id, child, ids) do
        {:ok, spec, ids} -> {:cont, {[spec | specs], ids}}
        {:error, _error} = error -> {:halt, error}
      end
    end)
    |> case do
      {:error, _error} = error ->
        error

      {specs, _ids} ->
        specs = Enum.reverse(specs)

        # child_spec/2 leaves start unchecked. OTP rejects a bad MFA here.
        case :supervisor.check_childspecs(specs) do
          :ok ->
            {:ok, specs}

          {:error, reason} ->
            {:error, error({:invalid_child_spec, reason}, [plugin_id], nil)}
        end
    end
  end

  defp normalize_child(plugin_id, child, ids) do
    case child_spec(child) do
      {:ok, %{id: id} = spec} ->
        if MapSet.member?(ids, id) do
          {:error, error({:invalid_child_spec, {:duplicate_id, id}}, [plugin_id], nil)}
        else
          {:ok, spec, MapSet.put(ids, id)}
        end

      {:ok, _spec} ->
        {:error, error({:invalid_child_spec, :missing_id}, [plugin_id], nil)}

      {:error, exception} ->
        {:error, error({:invalid_child_spec, Exception.message(exception)}, [plugin_id], nil)}
    end
  end

  defp child_spec(child) do
    try do
      {:ok, Supervisor.child_spec(child, [])}
    rescue
      exception -> {:error, exception}
    end
  end

  defp snapshot(ordered, children) do
    %{
      ids: Enum.map(ordered, fn {_app, manifest} -> manifest.id end),
      registrations: Enum.flat_map(ordered, fn {_app, manifest} -> manifest.registrations end),
      children: children
    }
  end

  defp error(reason, plugins, key) do
    %Error{reason: reason, plugins: plugins, key: key}
  end
end
