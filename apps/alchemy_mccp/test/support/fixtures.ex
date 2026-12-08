defmodule AlchemyMccp.TestSibling201 do
  @moduledoc false
  @behaviour Alchemy.Protocol.Handler
  @option 201

  @impl true
  def options, do: [@option]
  @impl true
  def init(opts), do: {:ok, opts, []}
  @impl true
  def negotiate(event, opts) do
    if opts[:notify], do: send(opts[:notify], {:mccp_sibling, @option, :negotiated, event})
    {:ok, opts, if(event == {:do, @option}, do: [{:will, @option}], else: [])}
  end

  @impl true
  def decode({:subnegotiation, @option, bin} = event, opts) do
    if opts[:notify], do: send(opts[:notify], {:mccp_sibling, @option, :decoded, event})
    {:frames, [{:mccp_sibling_sb, @option, bin}], opts}
  end

  def decode(_, opts), do: {:pass, opts}
  @impl true
  def encode(_, _), do: :pass
end

defmodule AlchemyMccp.TestStopSession do
  @moduledoc false
  @behaviour Alchemy.Session

  @impl true
  def init(_connection, _opts), do: {:ok, nil, []}
  @impl true
  def handle_frame({:line, "bye"}, state), do: {:stop, :normal, state, []}
  def handle_frame(_, state), do: {:ok, state, []}
end

defmodule AlchemyMccp.TestRaisingSession do
  @moduledoc false
  @behaviour Alchemy.Session

  @impl true
  def init(_connection, _opts), do: {:ok, nil, []}
  @impl true
  def handle_frame(_, state), do: {:ok, state, []}
  @impl true
  def terminate(_reason, _state), do: raise(RuntimeError, "session terminate fixture crash")
end
