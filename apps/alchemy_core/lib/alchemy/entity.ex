defmodule Alchemy.Entity do
  @moduledoc """
  Behaviour for an entity attached beneath `AlchemyCore.EntitySupervisor`.

  Implement the required callbacks, then attach the module with an ID and
  optional data. `attach/4` attaches an entity under the root, or under a
  container when `parent:` names that container. Optional `container?/0`
  marks a container; `child_specs/1` starts that entity's own helper
  processes. A container restarts only the failed child and those started
  after it, reusing the specs from its first start; the restart text below
  describes non-container entities. This example starts one named worker
  child:

      defmodule Game.Room do
        @behaviour Alchemy.Entity

        @impl true
        def init(attach_data), do: {:ok, attach_data}

        @impl true
        def handle_event(event, state) do
          worker = {:via, Registry, {AlchemyCore.Registry, {Game.RoomWorker, state.id}}}
          reply = GenServer.call(worker, {:handle, event})
          {:ok, reply, state}
        end

        @impl true
        def terminate(_reason, _state), do: :ok

        @impl true
        def child_specs(attach_data) do
          [
            %{
              id: {Game.RoomWorker, attach_data.id},
              start: {Game.RoomWorker, :start_link, [attach_data.id]}
            }
          ]
        end
      end

      defmodule Game.RoomWorker do
        use GenServer

        def start_link(id) do
          GenServer.start_link(__MODULE__, id,
            name: {:via, Registry, {AlchemyCore.Registry, {__MODULE__, id}}}
          )
        end

        def init(id), do: {:ok, id}
        def handle_call({:handle, event}, _from, id), do: {:reply, event.type, id}
      end

      {:ok, _branch} =
        AlchemyCore.EntitySupervisor.attach(:room_1, Game.Room, %{id: :room_1})

  `attach/4` returns after the server is ready. Supply the callback set before
  attaching; runtime validation returns `%AlchemyCore.Entity.ContractError{}`
  for an unloaded module or missing required callbacks. `child_specs/1` is
  optional and defaults to `[]`. A nested supervisor is just a child spec:
  its internal restarts are invisible to core, but if it exits, that top-level
  child exit fails and restarts the entire entity. Processes under a nested
  supervisor do not have an entity address; attach them separately if they
  need their own `{:entity, id}` route.

  The server can reach subtree processes through names included in
  `child_specs/1` or through `AlchemyCore.Registry`. `init/1` receives only
  `attach_data`, not the branch pid, so it cannot discover children from the
  branch. Game code that registers keys in `AlchemyCore.Registry` should
  prefix them with its own module (for example `{Game.Room.Worker, id}`) to
  avoid clashes with core's `{AlchemyCore.Entity, _}` and
  `{AlchemyCore.Entity.Branch, _}` keys.

  Core calls `init/1`, `handle_event/2`, and `terminate/2` from the entity's
  server process. Core calls optional `child_specs/1` from the Branch process
  during attach and each restart, before starting the server. Do not rely on
  `self()` or process-local state in `child_specs/1`; it does not run in the
  entity server and may run more than once.

    * `init/1` runs on every (re)start. Durable restarts receive the latest
      stored snapshot in the usual attach-data shape; transient restarts
      receive the original `attach_data`.
    * `handle_event/2` handles one event at a time, with the handler context
      set. A raise or exit crashes the entity subtree.
    * `terminate/2` runs on detach, restart teardown and after a callback
      error. A callback error does not trigger a final durable save. It does
      not run when the server is killed.
    * `child_specs/1` (optional) lists extra processes of the entity subtree,
      started before the server, in order.

  `handle_event/2` is serialized per entity. It is not protected from
  exceptions: a raise or exit fails the
  entity subtree and starts a fresh incarnation. A child process exiting for
  any reason, including `:normal`, has the same effect. Core honours a child
  spec's `shutdown` value but ignores its `restart` value. `terminate/2` may
  not run if the server is killed after its 5 s shutdown timeout or killed
  after the readiness publication timeout.

  See `AlchemyCore.EntitySupervisor` for attach errors, lifecycle calls,
  restart limits and `[:alchemy, :entity, :failed]` metadata, and
  `AlchemyCore.EventBus` for dispatch results and drop behavior.
  """

  @callback init(attach_data :: term()) :: {:ok, state :: term()} | {:stop, reason :: term()}

  @callback handle_event(event :: Alchemy.Event.t(), state :: term()) ::
              {:ok, reply :: term(), state :: term()}

  @callback terminate(reason :: term(), state :: term()) :: term()

  @callback child_specs(attach_data :: term()) :: [
              Supervisor.child_spec() | module() | {module(), term()}
            ]

  @callback container?() :: boolean()

  @optional_callbacks child_specs: 1, container?: 0

  @doc "The callbacks every entity module must export."
  @spec required_callbacks() :: [{atom(), arity()}]
  def required_callbacks, do: [init: 1, handle_event: 2, terminate: 2]

  @doc "Spawns a registered entity under `parent` with the given components."
  @spec spawn(term(), term() | nil, map()) :: {:ok, String.t()} | {:error, term()}
  defdelegate spawn(type_key, parent, components), to: Alchemy.Entity.Spawn
end
