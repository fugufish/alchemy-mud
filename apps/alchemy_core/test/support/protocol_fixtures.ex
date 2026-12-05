defmodule AlchemyCore.TestProtocol.Line do
  @behaviour Alchemy.Protocol.Handler
  @option 230

  @impl true
  def options, do: [@option]
  @impl true
  def init(opts), do: {:ok, opts, []}
  @impl true
  def negotiate(event, opts) do
    if opts[:notify], do: send(opts[:notify], {:negotiated, event})
    response = if event == {:do, @option}, do: [{:will, @option}], else: []
    {:ok, opts, response}
  end

  @impl true
  def decode({:line, "crash!"}, _opts), do: raise("fixture decode crash")
  def decode({:line, bin}, opts), do: {:frames, [{:test_line, bin}], opts}
  def decode(_event, opts), do: {:pass, opts}
  @impl true
  def encode({:echo, {:test_line, bin}}, opts), do: {:ok, ["<<", bin, ">>\r\n"], opts}
  def encode(_message, _opts), do: :pass
end

defmodule AlchemyCore.TestProtocol.Offer do
  @behaviour Alchemy.Protocol.Handler
  @impl true
  def options, do: [232]
  @impl true
  def init(opts), do: {:ok, opts, [{:will, 232}]}
  @impl true
  def negotiate(event, opts) do
    if opts[:notify], do: send(opts[:notify], {:negotiated, event})
    {:ok, opts, []}
  end

  @impl true
  def decode(_event, opts), do: {:pass, opts}
  @impl true
  def encode(_message, _opts), do: :pass
end

defmodule AlchemyCore.TestProtocol.Gated do
  @behaviour Alchemy.Protocol.Handler
  @impl true
  def options, do: [231]
  @impl true
  def init(_opts), do: {:ok, false, []}
  @impl true
  def negotiate({:do, 231}, _), do: {:ok, true, [{:will, 231}]}
  def negotiate(_, state), do: {:ok, state, []}
  @impl true
  def decode(_, state), do: {:pass, state}
  @impl true
  def encode(_, _), do: :pass
  @impl true
  def output_transform(true), do: {AlchemyCore.TestProtocol.Bracket, nil}
  def output_transform(false), do: nil
end

defmodule AlchemyCore.TestProtocol.Bracket do
  @behaviour Alchemy.Protocol.Transform
  @impl true
  def transform(bytes, state), do: {["[", bytes, "]"], state}
end

defmodule AlchemyCore.TestSession do
  @behaviour Alchemy.Session
  @impl true
  def init(%{connection: conn, peer: peer}, opts) do
    if opts[:notify], do: send(opts[:notify], {:session_started, conn, peer})
    {:ok, {conn, opts}, []}
  end

  @impl true
  def handle_frame(frame, {conn, opts} = state) do
    if opts[:notify], do: send(opts[:notify], {:session_frame, conn, frame})
    {:ok, state, []}
  end
end

defmodule AlchemyCore.TestEchoSession do
  @behaviour Alchemy.Session
  @impl true
  def init(%{connection: conn, peer: peer}, opts) do
    if opts[:notify], do: send(opts[:notify], {:session_started, conn, peer})
    {:ok, opts, []}
  end

  @impl true
  def handle_frame(frame, opts), do: {:ok, opts, [{:echo, frame}]}
end
