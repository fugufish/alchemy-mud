defmodule AlchemyMssp.TestStatus do
  @moduledoc false

  def start(players, uptime) when is_integer(uptime) do
    {:ok, pid} = Agent.start_link(fn -> %{players: players, uptime: uptime} end)
    pid
  end

  def put(pid, key, value) when key in [:players, :uptime] do
    Agent.update(pid, &Map.put(&1, key, value))
  end

  def players(agent), do: read(agent, :players)
  def uptime(agent), do: read(agent, :uptime)

  defp read(agent, key) do
    case Agent.get(agent, &Map.fetch!(&1, key)) do
      :raise -> raise RuntimeError, "#{key} raised"
      value -> value
    end
  end
end

defmodule AlchemyMssp.TestWire do
  @moduledoc false

  alias AlchemyCore.TestPipeline

  def opts(agent, extra \\ []) do
    [status: {AlchemyMssp.TestStatus, agent}, name: "TestMUD", notify: self()]
    |> Keyword.merge(extra)
  end

  def open(handlers, overrides \\ []) do
    TestPipeline.open(
      :test_transport,
      Keyword.merge(
        [handlers: handlers, session: {AlchemyCore.TestSession, notify: self()}],
        overrides
      )
    )
  end

  def body(players, uptime) when is_binary(players) and is_binary(uptime) do
    <<1, "NAME", 2, "TestMUD", 1, "PLAYERS", 2, players::binary, 1, "UPTIME", 2, uptime::binary>>
  end

  def sb(players, uptime) do
    <<255, 250, 70, body(players, uptime)::binary, 255, 240>>
  end

  def recv_exact(wire, n, timeout \\ 1_000) when is_integer(n) and n >= 0 do
    deadline = System.monotonic_time(:millisecond) + timeout

    case accumulate(wire, <<>>, deadline, fn acc -> byte_size(acc) >= n end) do
      {:ok, acc} ->
        <<exact::binary-size(^n), rest::binary>> = acc

        if rest == <<>> do
          {:ok, exact}
        else
          {:error, {:extra, exact, rest}}
        end

      other ->
        other
    end
  end

  def recv_until(target, suffix, timeout \\ 1_000)

  def recv_until(%{driver: :test_transport} = wire, suffix, timeout) when is_binary(suffix) do
    deadline = System.monotonic_time(:millisecond) + timeout
    accumulate(wire, <<>>, deadline, &ends_with?(&1, suffix))
  end

  def recv_until(socket, suffix, timeout) when is_port(socket) and is_binary(suffix) do
    deadline = System.monotonic_time(:millisecond) + timeout
    read_port(socket, <<>>, deadline, &ends_with?(&1, suffix))
  end

  def refute_bytes(%{driver: :test_transport, client: client}, ms)
      when is_integer(ms) and ms >= 0 do
    Process.sleep(ms)
    queued = client |> :sys.get_state() |> Map.fetch!(:output) |> :queue.to_list()
    if queued == [], do: :ok, else: {:error, queued}
  end

  def sb_body(bytes) when is_binary(bytes) do
    bytes |> raw_sb_body() |> unescape_iac()
  end

  def raw_sb_body(<<255, 250, 70, rest::binary>> = bytes) do
    suffix = <<255, 240>>
    size = byte_size(rest) - byte_size(suffix)

    if size < 0 do
      raise ArgumentError, "truncated MSSP subnegotiation: #{inspect(bytes)}"
    end

    <<body::binary-size(^size), ^suffix::binary>> = rest
    body
  end

  def parse(body) when is_binary(body) do
    body
    |> :binary.split(<<1>>, [:global, :trim_all])
    |> Enum.map(fn group ->
      [name | values] = :binary.split(group, <<2>>, [:global])
      {name, values}
    end)
  end

  defp accumulate(wire, acc, deadline, done?) do
    if done?.(acc) do
      {:ok, acc}
    else
      remaining = deadline - System.monotonic_time(:millisecond)

      if remaining <= 0 do
        {:error, {:timeout, acc}}
      else
        case read_chunk(wire, remaining) do
          {:ok, chunk} -> accumulate(wire, acc <> chunk, deadline, done?)
          {:error, :timeout} -> {:error, {:timeout, acc}}
          other -> other
        end
      end
    end
  end

  defp read_port(socket, acc, deadline, done?) do
    if done?.(acc) do
      {:ok, acc}
    else
      remaining = deadline - System.monotonic_time(:millisecond)

      if remaining <= 0 do
        {:error, {:timeout, acc}}
      else
        case :gen_tcp.recv(socket, 0, remaining) do
          {:ok, chunk} -> read_port(socket, acc <> chunk, deadline, done?)
          {:error, reason} -> {:error, {reason, acc}}
        end
      end
    end
  end

  defp read_chunk(wire, timeout) do
    try do
      TestPipeline.recv(wire, timeout)
    catch
      :exit, {:timeout, _} -> {:error, :timeout}
    end
  end

  defp ends_with?(acc, suffix) do
    size = byte_size(suffix)
    byte_size(acc) >= size and binary_part(acc, byte_size(acc) - size, size) == suffix
  end

  defp unescape_iac(body) do
    :binary.replace(body, <<255, 255>>, <<255>>, [:global])
  end
end
