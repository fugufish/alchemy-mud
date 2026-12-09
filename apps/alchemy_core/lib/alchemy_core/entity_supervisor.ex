defmodule AlchemyCore.EntitySupervisor do
  @moduledoc """
  The entity root: a `DynamicSupervisor` of one `AlchemyCore.Entity.Branch`
  per attached entity. Branches are `:temporary`, so an entity failure never
  restarts the root or any other core service.

  ```text
  AlchemyCore.Supervisor
  └─ AlchemyCore.EntitySupervisor (DynamicSupervisor, :one_for_one)
     └─ AlchemyCore.Entity.Branch (one per root ID, temporary)
        ├─ child_specs(attach_data) children (in order)
        ├─ AlchemyCore.Entity.Contents (containers only)
        │  └─ AlchemyCore.Entity.Branch (one per child ID, temporary)
        └─ AlchemyCore.Entity.Server (last)
  ```

  Branches register `{AlchemyCore.Entity.Branch, entity_id}` in
  `AlchemyCore.Registry` with `%{parent: parent_id | nil, container: boolean}`.
  A ready server registers
  `{AlchemyCore.Entity, entity_id}` in the same registry. Ready means its
  `init/1` returned `{:ok, state}` and it has been published after all subtree
  children started. `:restarting` also covers a first start still in progress.

  ## Attach and lifecycle

  `attach(entity_id, module, attach_data \\ nil, opts \\ [])` validates the
  required `Alchemy.Entity` callbacks before starting a branch. It returns
  `{:ok, branch_pid}` only after the first subtree is ready. Possible errors
  include:

    * `{:error, %AlchemyCore.Entity.ContractError{module: module, missing: callbacks}}`
      for an unloaded module (`missing: [], reason: :not_loaded`) or missing
      required callbacks (`missing` lists `{name, arity}` pairs).
    * `{:error, {:already_attached, entity_id}}` when that ID is attached.
    * `{:error, {:invalid_child_specs, reason}}` when the first
      `child_specs/1` result is unusable: `{:duplicate_id, id}` when child IDs
      repeat or use the reserved `AlchemyCore.Entity.Server` ID, or, for a
      container only, the reserved `AlchemyCore.Entity.Contents` ID,
      `{:bad_return, value}` when it does not return a list, or
      `{kind, reason}` when it or child spec normalization raises, throws or
      exits.
    * `{:error, {:init_failed, {child_id, reason}}}` when the initial entity
      or child start fails. No part of that failed attachment remains.
    * `{:error, {:invalid_option, {:container, value}}}` when the `container:`
      option or the module's `container?/0` result is not a boolean.
    * `{:error, {:parent_not_found, parent_id}}` when no entity is attached
      as `parent_id`, `{:error, {:parent_not_container, parent_id}}` when it
      is not a container, and `{:error, {:parent_unavailable, parent_id}}`
      when its Contents is down or stops during the call.
    * `{:error, reason}` for other startup errors returned by the dynamic root.

  `opts` accepts `max_restarts` (default `3`) and `max_seconds` (default `5`),
  `container: boolean` (overrides the module's optional `container?/0`,
  default `false`), and `parent: parent_id`. Without `parent:` the entity is
  attached under this root. With it, the entity is attached under that
  container's `AlchemyCore.Entity.Contents`; the call waits without a timeout
  for the child's first start, which blocks only that container's Contents.
  A container restarts with `:rest_for_one`, described in
  `AlchemyCore.Entity.Branch`; the rest of this section describes
  non-container entities.
  Every top-level child exit, including `:normal`, fails the whole entity;
  child spec `restart` values are ignored and `shutdown` values are honoured.
  Failures within the sliding window restart the whole subtree. Once failures
  exceed `max_restarts`, the branch gives up and the entity becomes
  `:not_found`. Each restart calls `child_specs/1` and `Alchemy.Entity.init/1`
  again. A durable entity reloads its latest stored snapshot, restoring
  component state as of the last successful flush; a transient entity uses its
  original `attach_data`. An unusable
  `child_specs/1` result on a restart is a counted failure of that
  incarnation, not a branch crash.

  `status/1` returns `:running` when ready, `:restarting` while attached but
  not ready, or `:not_found`. `whereis/1` returns the ready live server pid or
  `nil`. `detach/1` returns `:ok` after the subtree is gone, or
  `{:error, :not_found}`. The initial `init/1` and child starts run while the
  root starts the branch, so a slow first initialization blocks other root
  attaches and detaches until it finishes. `children/1` lists a container's
  live child IDs from its Contents.

  See `AlchemyCore.EventBus` for the `[:alchemy, :entity, :failed]` event and
  all its metadata. A branch crash is a core bug: the temporary branch and its
  subtree are removed without restarting the entity and without emitting the
  entity `:failed` telemetry event.
  """

  use DynamicSupervisor, restart: :permanent

  alias AlchemyCore.Entity.{Branch, Contents, ContractError}

  @registry AlchemyCore.Registry

  def start_link(opts) do
    DynamicSupervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts), do: DynamicSupervisor.init(strategy: :one_for_one)

  @doc """
  Validates `module` and attaches the entity `entity_id`. Returns once the
  entity is ready. Options: `max_restarts` (default 3), `max_seconds`
  (default 5), `container` (default from `container?/0`, else `false`) and
  `parent` (a container ID; default the root).
  """
  @spec attach(term(), module(), term(), keyword()) ::
          {:ok, pid()}
          | {:error,
             ContractError.t()
             | {:already_attached, term()}
             | {:init_failed, {term(), term()}}
             | {:invalid_child_specs, term()}
             | {:invalid_option, {:container, term()}}
             | {:parent_not_found, term()}
             | {:parent_not_container, term()}
             | {:parent_unavailable, term()}
             | term()}
  def attach(entity_id, module, attach_data \\ nil, opts \\ []) do
    with :ok <- validate(module),
         {:ok, container} <- container_flag(module, opts) do
      parent_id = Keyword.get(opts, :parent)

      branch_opts =
        opts
        |> Keyword.drop([:parent, :container, :parent_id, :strategy])
        |> Keyword.merge(
          container: container,
          parent_id: parent_id,
          strategy: if(container, do: :rest_for_one, else: :one_for_all)
        )

      args = {entity_id, module, attach_data, branch_opts}

      case parent_id do
        nil -> args |> start_root() |> unwrap_start()
        parent_id -> start_parented(parent_id, args)
      end
    end
  end

  @doc """
  Detaches `entity_id`, stopping its subtree. Returns after it is gone.

  A parented entity is stopped through its container's Contents; a root
  entity through this supervisor.
  """
  @spec detach(term()) :: :ok | {:error, :not_found}
  def detach(entity_id) do
    case branch_entry(entity_id) do
      nil ->
        {:error, :not_found}

      {pid, %{parent: nil}} ->
        AlchemyCore.Entity.BootLoader.notify_detached(entity_id)
        DynamicSupervisor.terminate_child(__MODULE__, pid)

      {_pid, %{parent: parent_id}} ->
        with contents when is_pid(contents) <- live(Contents, parent_id),
             {:ok, result} <-
               call_contents(fn -> Contents.terminate_child(contents, entity_id) end) do
          result
        else
          _gone -> {:error, :not_found}
        end
    end
  end

  @doc """
  The IDs of the live children of the container `container_id`, in attach
  order. Reads the container's Contents directly, never its server, so it is
  safe to call from inside an entity callback.

  Returns `{:error, :not_found}` when no live Branch has that ID,
  `{:error, :not_container}` when it is not a container, and
  `{:error, :unavailable}` while the container's Contents is down.
  """
  @spec children(term()) :: {:ok, [term()]} | {:error, :not_found | :not_container | :unavailable}
  def children(container_id) do
    case branch_entry(container_id) do
      nil ->
        {:error, :not_found}

      {_pid, %{container: false}} ->
        {:error, :not_container}

      {_pid, %{container: true}} ->
        with contents when is_pid(contents) <- live(Contents, container_id),
             {:ok, children} <- call_contents(fn -> Contents.children(contents) end) do
          {:ok, Enum.map(children, fn {id, _pid} -> id end)}
        else
          _gone -> {:error, :unavailable}
        end
    end
  end

  @doc "The ready, live server of `entity_id`, or `nil`."
  @spec whereis(term()) :: pid() | nil
  def whereis(entity_id), do: live(AlchemyCore.Entity, entity_id)

  @doc "`:running` when ready, `:restarting` when attached but not ready, else `:not_found`."
  @spec status(term()) :: :running | :restarting | :not_found
  def status(entity_id) do
    cond do
      whereis(entity_id) -> :running
      branch(entity_id) -> :restarting
      true -> :not_found
    end
  end

  defp start_root(args), do: DynamicSupervisor.start_child(__MODULE__, {Branch, args})

  defp start_parented(parent_id, args) do
    case branch_entry(parent_id) do
      nil ->
        {:error, {:parent_not_found, parent_id}}

      {_pid, %{container: false}} ->
        {:error, {:parent_not_container, parent_id}}

      {_pid, %{container: true}} ->
        with contents when is_pid(contents) <- live(Contents, parent_id),
             {:ok, result} <- call_contents(fn -> Contents.start_child(contents, args) end) do
          unwrap_start(result)
        else
          _gone -> {:error, {:parent_unavailable, parent_id}}
        end
    end
  end

  defp unwrap_start({:ok, pid}), do: {:ok, pid}
  defp unwrap_start({:error, {:shutdown, {:init_failed, _} = reason}}), do: {:error, reason}
  defp unwrap_start({:error, {:shutdown, {:already_attached, _} = reason}}), do: {:error, reason}

  defp unwrap_start({:error, {:shutdown, {:invalid_child_specs, _} = reason}}),
    do: {:error, reason}

  defp unwrap_start({:error, reason}), do: {:error, reason}

  # Runs a call to a Contents process. Only an exit because that process is
  # gone becomes `:down`; any other exit propagates.
  defp call_contents(fun) do
    {:ok, fun.()}
  catch
    :exit, {reason, {GenServer, :call, _}} = call_exit ->
      if down?(reason), do: :down, else: exit(call_exit)
  end

  defp down?(:noproc), do: true
  defp down?(:normal), do: true
  defp down?(:shutdown), do: true
  defp down?({:shutdown, _}), do: true
  defp down?(:killed), do: true
  defp down?({:nodedown, _}), do: true
  defp down?(_reason), do: false

  defp container_flag(module, opts) do
    value =
      case Keyword.fetch(opts, :container) do
        {:ok, value} ->
          value

        :error ->
          if function_exported?(module, :container?, 0), do: module.container?(), else: false
      end

    if is_boolean(value),
      do: {:ok, value},
      else: {:error, {:invalid_option, {:container, value}}}
  end

  defp branch(entity_id), do: live(Branch, entity_id)

  defp branch_entry(entity_id) do
    case Registry.lookup(@registry, {Branch, entity_id}) do
      [{pid, value}] -> if Process.alive?(pid), do: {pid, value}
      [] -> nil
    end
  end

  defp live(prefix, entity_id) do
    case Registry.lookup(@registry, {prefix, entity_id}) do
      [{pid, _value}] -> if Process.alive?(pid), do: pid
      [] -> nil
    end
  end

  defp validate(module) do
    case Code.ensure_loaded(module) do
      {:module, ^module} ->
        case Enum.reject(Alchemy.Entity.required_callbacks(), fn {name, arity} ->
               function_exported?(module, name, arity)
             end) do
          [] -> :ok
          missing -> {:error, %ContractError{module: module, missing: missing}}
        end

      {:error, _reason} ->
        {:error, %ContractError{module: module, reason: :not_loaded}}
    end
  end
end
