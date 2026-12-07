defmodule AlchemyTelnet.TestSibling do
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
  def decode({:subnegotiation, 201, bin} = event, opts) do
    if opts[:notify], do: send(opts[:notify], {:sibling, :decoded, event})
    {:frames, [{:sibling_sb, bin}], opts}
  end

  def decode(_, opts), do: {:pass, opts}
  @impl true
  def encode(_, _), do: :pass
end

defmodule AlchemyTelnet.TestQMethodOption do
  @behaviour Alchemy.Protocol.Handler
  @q Module.concat([AlchemyTelnet, QMethod])

  @impl true
  def options, do: [202]
  @impl true
  def init(_opts), do: {:ok, apply(@q, :new, []), []}
  @impl true
  def negotiate({:timeout, 202}, q) do
    {q, outs} = apply(@q, :timeout, [q, :us, 202])
    {:ok, q, outs}
  end

  def negotiate(event, q) do
    {q, outs} = apply(@q, :inbound, [q, event, true])
    {:ok, q, outs}
  end

  @impl true
  def decode(_, q), do: {:pass, q}
  @impl true
  def encode(_, _), do: :pass
end
