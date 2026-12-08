for option <- [201, 202, 203] do
  module = Module.concat([AlchemyEor, "TestSibling#{option}"])

  defmodule module do
    @behaviour Alchemy.Protocol.Handler
    @option option

    @impl true
    def options, do: [@option]
    @impl true
    def init(opts), do: {:ok, opts, []}
    @impl true
    def negotiate(event, opts) do
      if opts[:notify], do: send(opts[:notify], {:eor_sibling, @option, :negotiated, event})
      {:ok, opts, if(event == {:do, @option}, do: [{:will, @option}], else: [])}
    end

    @impl true
    def decode({:subnegotiation, @option, bin} = event, opts) do
      if opts[:notify], do: send(opts[:notify], {:eor_sibling, @option, :decoded, event})
      {:frames, [{:eor_sibling_sb, @option, bin}], opts}
    end

    def decode(_, opts), do: {:pass, opts}
    @impl true
    def encode(_, _), do: :pass
  end
end
