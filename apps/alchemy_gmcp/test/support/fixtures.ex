defmodule AlchemyGmcp.TestSibling do
  @moduledoc false
  @behaviour Alchemy.Protocol.Handler

  @impl true
  def options, do: [202]
  @impl true
  def init(opts), do: {:ok, opts, []}
  @impl true
  def negotiate(event, opts) do
    if opts[:notify], do: send(opts[:notify], {:sibling, :negotiated, event})
    {:ok, opts, if(event == {:do, 202}, do: [{:will, 202}], else: [])}
  end

  @impl true
  def decode(event, opts) do
    if opts[:notify], do: send(opts[:notify], {:sibling, :decoded, event})

    case event do
      {:subnegotiation, 202, bin} -> {:frames, [{:sibling_sb, bin}], opts}
      _ -> {:pass, opts}
    end
  end

  @impl true
  def encode(_, _), do: :pass
end

defmodule AlchemyGmcp.RaisingPayload do
  @moduledoc false
  defstruct []
end

defimpl JSON.Encoder, for: AlchemyGmcp.RaisingPayload do
  def encode(_value, _encoder), do: raise("encoder failed")
end
