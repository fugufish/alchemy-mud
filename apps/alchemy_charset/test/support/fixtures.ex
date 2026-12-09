defmodule AlchemyCharset.TestSibling do
  @behaviour Alchemy.Protocol.Handler

  @impl true
  def options, do: [201]

  @impl true
  def init(opts), do: {:ok, opts, []}

  @impl true
  def negotiate(event, opts) do
    if opts[:notify], do: send(opts[:notify], {:sibling, :negotiated, event})
    {:ok, opts, if(event == {:do, 201}, do: [{:will, 201}], else: [])}
  end

  @impl true
  def decode({:subnegotiation, 201, bin}, opts) do
    {:frames, [{:sibling_sb, bin}], opts}
  end

  def decode({:subnegotiation, _, _} = event, opts) do
    if opts[:notify], do: send(opts[:notify], {:sibling, :saw, event})
    {:pass, opts}
  end

  def decode(_event, opts), do: {:pass, opts}

  @impl true
  def encode(_message, _opts), do: :pass
end

defmodule AlchemyCharset.Wire do
  @moduledoc false
  import ExUnit.Assertions

  alias AlchemyCore.TestPipeline

  @will42 <<255, 251, 42>>
  @do42 <<255, 253, 42>>
  @request <<255, 250, 42, 1, 32, "UTF-8", 32, "US-ASCII", 255, 240>>

  def will42, do: @will42
  def do42, do: @do42
  def wont42, do: <<255, 252, 42>>
  def dont42, do: <<255, 254, 42>>
  def request, do: @request

  def drain_offer(wire) do
    assert_recv(wire, @will42)
    assert_recv(wire, @do42)
    wire
  end

  def assert_recv(wire, expected) do
    assert {:ok, bytes} = TestPipeline.recv(wire)
    assert bytes == expected
    bytes
  end

  # A timed-out `recv/2` leaves the test transport waiting on that call, so the
  # next chunk would be delivered to the dead caller. Clear the waiter after
  # the silence assertion the plan requires.
  def assert_silent(wire) do
    assert {:timeout, _} = catch_exit(TestPipeline.recv(wire, 200))
    :sys.replace_state(wire.client, fn state -> %{state | recv: nil} end)
    assert flush_gen_replies() == []
  end

  def sb(payload) when is_binary(payload) do
    <<255, 250, 42, payload::binary, 255, 240>>
  end

  def accepted(name) when is_binary(name), do: sb(<<2, name::binary>>)
  def rejected, do: sb(<<3>>)
  def ttable_rejected, do: sb(<<5>>)

  defp flush_gen_replies(acc \\ []) do
    receive do
      {ref, {:ok, bytes}} = reply when is_reference(ref) and is_binary(bytes) ->
        flush_gen_replies([reply | acc])

      {ref, {:error, _reason}} = reply when is_reference(ref) ->
        flush_gen_replies([reply | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end

defmodule AlchemyCharset.TestCapture do
  @behaviour Alchemy.Session

  def start_link do
    Agent.start_link(fn -> [] end, name: __MODULE__)
  end

  def frames, do: Agent.get(__MODULE__, &Enum.reverse/1)

  @impl true
  def init(_context, _opts), do: {:ok, nil, []}

  @impl true
  def handle_frame(frame, state) do
    Agent.update(__MODULE__, &[frame | &1])
    {:ok, state, []}
  end
end
