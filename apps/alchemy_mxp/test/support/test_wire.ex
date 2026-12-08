defmodule AlchemyMxp.TestWire do
  @moduledoc false

  alias AlchemyCore.TestPipeline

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

  def take(%{client: client}) do
    state = :sys.get_state(client)
    bytes = state.output |> :queue.to_list() |> IO.iodata_to_binary()
    :sys.replace_state(client, fn current -> %{current | output: :queue.new()} end)
    bytes
  end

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
end
