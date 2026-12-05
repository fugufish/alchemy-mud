defmodule Alchemy.EventHandler do
  @moduledoc """
  Behaviour for a plugin event handler.

  `handle_event/2` receives an `Alchemy.Event` and the registration's config.
  Return `:ok` or `{:ok, value}` for success. For synchronous handlers, the
  value in `{:ok, value}` is collected in the dispatch results. Returning
  `{:error, reason}`, raising, or throwing counts as a failure. A synchronous
  failure stops later handlers and is returned to the dispatcher; an
  asynchronous failure is reported by the bus.
  """

  @callback handle_event(Alchemy.Event.t(), config :: term()) ::
              :ok | {:ok, term()} | {:error, term()}
end
