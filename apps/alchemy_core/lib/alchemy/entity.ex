defmodule Alchemy.Entity do
  @moduledoc """
  Behaviour for an entity attached beneath `AlchemyCore.EntitySupervisor`.

  Core calls these callbacks from the entity's server process:

    * `init/1` runs on every (re)start with the original `attach_data`.
    * `handle_event/2` handles one event at a time, with the handler context
      set. A raise or exit crashes the entity subtree.
    * `terminate/2` runs on detach, restart teardown and after a callback
      error. It does not run when the server is killed.
    * `child_specs/1` (optional) lists extra processes of the entity subtree,
      started before the server, in order.
  """

  @callback init(attach_data :: term()) :: {:ok, state :: term()} | {:stop, reason :: term()}

  @callback handle_event(event :: Alchemy.Event.t(), state :: term()) ::
              {:ok, reply :: term(), state :: term()}

  @callback terminate(reason :: term(), state :: term()) :: term()

  @callback child_specs(attach_data :: term()) :: [
              Supervisor.child_spec() | module() | {module(), term()}
            ]

  @optional_callbacks child_specs: 1

  @doc "The callbacks every entity module must export."
  @spec required_callbacks() :: [{atom(), arity()}]
  def required_callbacks, do: [init: 1, handle_event: 2, terminate: 2]
end
