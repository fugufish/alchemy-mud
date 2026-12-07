defmodule AlchemyNaws.TestSibling do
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
  def decode({:subnegotiation, 201, bin}, opts), do: {:frames, [{:sibling_sb, bin}], opts}

  def decode({:subnegotiation, _, _} = event, opts) do
    if opts[:notify], do: send(opts[:notify], {:sibling, :saw, event})
    {:pass, opts}
  end

  def decode(_, opts), do: {:pass, opts}
  @impl true
  def encode(_, _), do: :pass
end

defmodule AlchemyNaws.TestCapture do
  @behaviour Alchemy.Session

  def start_link, do: Agent.start_link(fn -> [] end, name: __MODULE__)
  def frames, do: Agent.get(__MODULE__, &Enum.reverse/1)

  @impl true
  def init(_connection, _opts), do: {:ok, nil, []}

  @impl true
  def handle_frame(frame, state) do
    Agent.update(__MODULE__, &[frame | &1])
    {:ok, state, []}
  end
end

defmodule AlchemyNaws.TestWire do
  @moduledoc false
  import ExUnit.Assertions
  alias AlchemyCore.TestPipeline
  @handler Module.concat([AlchemyNaws, Handler])

  def open(extra_handlers \\ [], overrides \\ []) do
    apply(@handler, :options, [])

    opts = [
      handlers: [{@handler, notify: self()} | extra_handlers],
      session: {AlchemyCore.TestSession, notify: self()}
    ]

    wire = TestPipeline.open(:test_transport, Keyword.merge(opts, overrides))
    assert {:ok, <<255, 253, 31>>} = TestPipeline.recv(wire)
    wire
  end

  def enable(wire) do
    assert :ok = TestPipeline.send_bytes(wire, <<255, 251, 31>>)
    assert_silent(wire)
    assert_receive {:alchemy_naws, :negotiated, {:will, 31}, {:yes, :empty}}
  end

  def assert_silent(wire) do
    assert {:timeout, _} = catch_exit(TestPipeline.recv(wire, 200))
    :sys.replace_state(wire.client, fn state -> %{state | recv: nil} end)
    :ok
  end

  def sb(body), do: [<<255, 250, 31>>, body, <<255, 240>>]
  def send_sb(wire, body), do: TestPipeline.send_bytes(wire, sb(body))
end
