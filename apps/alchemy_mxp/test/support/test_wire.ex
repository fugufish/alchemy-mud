defmodule AlchemyMxp.TestWire do
  @moduledoc false

  alias AlchemyCore.{Connection, TestPipeline}
  alias AlchemyMxp.Handler

  @drain_ms 1_000

  @will <<255, 251, 91>>
  @wont <<255, 252, 91>>
  @do_bytes <<255, 253, 91>>
  @dont <<255, 254, 91>>
  @start <<255, 250, 91, 255, 240>>
  @reenable <<255, 251, 91, 255, 250, 91, 255, 240>>

  def will, do: @will
  def wont, do: @wont
  def do_bytes, do: @do_bytes
  def dont, do: @dont
  def start_bytes, do: @start
  def reenable, do: @reenable

  def mode(:open), do: <<27, "[0z">>
  def mode(:secure), do: <<27, "[1z">>
  def mode(:locked), do: <<27, "[2z">>
  def mode(:reset), do: <<27, "[3z">>

  def open(extra \\ [], overrides \\ []) do
    open_handlers([{AlchemyMxp.Handler, []} | extra], overrides)
  end

  def open_handlers(handlers, overrides \\ []) do
    session = Keyword.get(overrides, :session, {AlchemyCore.TestSession, notify: self()})
    rest = Keyword.delete(overrides, :session)

    TestPipeline.open(
      :test_transport,
      Keyword.merge([handlers: handlers, session: session], rest)
    )
  end

  # One write is in flight at a time. Wait until that write is acked before
  # reading the client queue, so a later chunk cannot be missed and an empty
  # read still means nothing was sent.
  def take(%{client: client, conn: conn}) do
    await_drained(conn, System.monotonic_time(:millisecond) + @drain_ms)
    state = :sys.get_state(client)
    bytes = state.output |> :queue.to_list() |> IO.iodata_to_binary()
    :sys.replace_state(client, fn current -> %{current | output: :queue.new()} end)
    bytes
  end

  def init_state do
    {:ok, state, _outs} = Handler.init([])
    state
  end

  # State is the second element of either the current three-tuple or the T9
  # four-tuple. Matching the four-tuple here is a dead clause while
  # `negotiate/2` is still inferred as a three-tuple.
  def negotiate_state(event, state) do
    [:ok, next | _rest] = Tuple.to_list(Handler.negotiate(event, state))
    next
  end

  def q_state(%{q: q}), do: q

  def wire_outs(outs) do
    outs
    |> Enum.map(fn
      {:subnegotiation, option, payload} ->
        AlchemyCore.Telnet.Encoder.command(:subnegotiation, {option, payload})

      {verb, option} ->
        AlchemyCore.Telnet.Encoder.command(verb, option)
    end)
    |> IO.iodata_to_binary()
  end

  defp await_drained(conn, deadline) do
    case Connection.info(conn) do
      %{queued_bytes: 0} ->
        :ok

      %{queued_bytes: queued} ->
        if System.monotonic_time(:millisecond) >= deadline do
          ExUnit.Assertions.flunk(
            "output queue did not drain within #{@drain_ms}ms (#{queued} bytes still queued)"
          )
        else
          receive do
          after
            1 -> :ok
          end

          await_drained(conn, deadline)
        end
    end
  end
end
