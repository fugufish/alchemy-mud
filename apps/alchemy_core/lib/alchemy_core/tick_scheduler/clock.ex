defmodule AlchemyCore.TickScheduler.Clock do
  @moduledoc """
  The tick scheduler's time and timer seam.

  A clock is injected as `{module, state}`; the scheduler passes the same
  `state` to both callbacks. Times are integer milliseconds in a monotonic
  domain, never wall-clock time, and `send_at/4` deadlines are absolute
  values in that same domain.
  """

  @typedoc "An injected clock: its callback module and the state passed to it."
  @type t :: {module(), term()}

  @doc "The current monotonic time in milliseconds."
  @callback monotonic_ms(state :: term()) :: integer()

  @doc """
  Sends `message` to `pid` once monotonic time reaches the absolute
  `deadline_ms`; a deadline already due is sent at once.
  """
  @callback send_at(state :: term(), pid(), message :: term(), deadline_ms :: integer()) ::
              reference()

  @doc "Calls `monotonic_ms/1` on an injected clock."
  @spec monotonic_ms(t()) :: integer()
  def monotonic_ms({module, state}), do: module.monotonic_ms(state)

  @doc "Calls `send_at/4` on an injected clock."
  @spec send_at(t(), pid(), term(), integer()) :: reference()
  def send_at({module, state}, pid, message, deadline_ms),
    do: module.send_at(state, pid, message, deadline_ms)
end

defmodule AlchemyCore.TickScheduler.Clock.System do
  @moduledoc """
  The production clock: the VM's monotonic time and absolute monotonic
  timers. Its state is unused (`nil`).
  """

  @behaviour AlchemyCore.TickScheduler.Clock

  @impl true
  def monotonic_ms(_state), do: System.monotonic_time(:millisecond)

  @impl true
  def send_at(_state, pid, message, deadline_ms),
    do: Process.send_after(pid, message, deadline_ms, abs: true)
end
