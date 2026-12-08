defmodule AlchemyMtts.TestSibling do
  @moduledoc false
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
