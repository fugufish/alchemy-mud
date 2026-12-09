defmodule Alchemy.EventHandler do
  @moduledoc """
  Behaviour for a plugin event handler.

  `handle_event/2` receives an `Alchemy.Event` and the registration's config.
  Return `:ok` or `{:ok, value}` for success. For synchronous handlers, the
  value in `{:ok, value}` is collected in the dispatch results. Returning
  `{:error, reason}`, raising, or throwing counts as a failure. A synchronous
  failure stops later handlers and is returned to the dispatcher; an
  asynchronous failure is reported by the bus.

  **A system never changes component data directly.** A handler that acts on
  entities queries their ids and emits an event to each one, so every entity
  applies its own change in its own `handle_event/2`. Use `Alchemy.Systems`,
  which does this with `AlchemyCore.EventBus.emit/1`; a handler cannot nest
  `dispatch`.
  """

  @callback handle_event(Alchemy.Event.t(), config :: term()) ::
              :ok | {:ok, term()} | {:error, term()}
end
